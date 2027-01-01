'use strict';
'require view';
'require uci';
'require fs';
'require ui';
'require rpc';
'require poll';
'require network';

/* LuCI's E() treats a plain string as HTML. This page shows text that comes from
 * outside - device names from DHCP, places from the address search, zone names -
 * so here a plain string is always plain text (nothing in it can run). */
var E = (function(E0) {
	function text(v) { return (typeof v === 'string' || typeof v === 'number') ? [ String(v) ] : v; }
	return function(tag, attr, data) {
		return arguments.length < 3 ? E0(tag, text(attr)) : E0(tag, attr, text(data));
	};
})(window.E);

/* The page's text in the router's language: LobbyFence's own catalog
 * (lf-i18n.js and its i18n-<language>.json - the same on every firmware), else
 * the English it is written in. Not LuCI's translations: a language LobbyFence
 * has no catalog for would get a few of LuCI's words (often meant for something
 * else) in an English page. */
var _ = function(s) {
	var t = window.LFI18N && window.LFI18N.tr(s);
	return t != null ? t : String(s);
};
/* a text for the catalogs that is translated later, where it is used (the
 * games' names: their English ones are kept as well) */
function N_(s) { return s; }

/*
 * LobbyFence - map (landing page)
 * Draw where a zone's game servers may be, watch allowed / blocked servers,
 * and check the geolocation service. MapLibre GL JS (ES module, WebGL2)
 * with OpenFreeMap vector tiles, recoloured per theme.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

/* What went wrong in this browser, for the debug report: script errors,
 * failed promises, error messages the page showed, map errors. The newest 60,
 * a message repeated in a row is counted instead of stored again. */
var LF_ERRORS = window.LF_ERRORS = window.LF_ERRORS || [];
function noteError(kind, msg) {
	var last = LF_ERRORS[LF_ERRORS.length - 1];
	msg = String(msg == null ? '' : msg).replace(/#t=[0-9a-f]+/g, '#t=…').slice(0, 600);
	if (last && last.kind === kind && last.msg === msg) { last.n++; last.t = Date.now(); return; }
	LF_ERRORS.push({ t: Date.now(), kind: kind, msg: msg, n: 1 });
	if (LF_ERRORS.length > 60)
		LF_ERRORS.shift();
}
if (!window.LF_ERRORS_HOOKED && typeof window.addEventListener === 'function') {
	window.LF_ERRORS_HOOKED = true;
	window.addEventListener('error', function(ev) {
		var el = ev.target;
		if (el && el !== window && (el.src || el.href))   /* a script / style / image that did not load */
			noteError('load', (el.tagName || '').toLowerCase() + ' ' + (el.src || el.href));
		else
			noteError('script', (ev.error && ev.error.stack) || ((ev.message || 'error') +
				(ev.filename ? ' (' + ev.filename.replace(/^.*\//, '') + ':' + ev.lineno + ':' + ev.colno + ')' : '')));
	}, true);
	window.addEventListener('unhandledrejection', function(ev) {
		var r = ev.reason;
		noteError('promise', r && (r.stack || r.message) || r);
	});
	/* error messages shown on the page (a failed save, a refused command, ...) */
	var addNote = ui.addNotification;
	if (typeof addNote === 'function') ui.addNotification = function(title, children, type) {
		var node = addNote.apply(ui, arguments);
		if (/error|danger|warning/.test(String(type || '')))
			noteError('shown', ((title ? title + ': ' : '') + (node && node.textContent || '')).replace(/^\s*×/, '').trim());
		return node;
	};
}

var MAPLIBRE_VERSION = '6.15.0';

/* the same page runs on FreshTomato (inside a small LuCI stand-in): no lag
 * simulator there, and its firewall limits zone names to 16 characters */
var TOMATO = window.LF_PLATFORM === 'tomato';
var MERLIN = window.LF_PLATFORM === 'merlin';
var DDWRT = window.LF_PLATFORM === 'ddwrt';
var UNIFI = window.LF_PLATFORM === 'unifi';
var MIKROTIK = window.LF_PLATFORM === 'mikrotik';
/* FreshTomato and Merlin: the page runs outside LuCI, with a Settings tab */
var EMBED = TOMATO || MERLIN || DDWRT || UNIFI || MIKROTIK;
var ZONE_ID_MAX = EMBED ? 12 : 32;
var MAPLIBRE_BASES = [
	'https://unpkg.com/maplibre-gl@' + MAPLIBRE_VERSION + '/dist',
	'https://cdn.jsdelivr.net/npm/maplibre-gl@' + MAPLIBRE_VERSION + '/dist'
];
var MAP_STYLE = 'https://tiles.openfreemap.org/styles/positron';
var RASTER_SOURCE = {
	type: 'raster',
	tiles: [ 'https://tile.openstreetmap.org/{z}/{x}/{y}.png' ],
	tileSize: 256,
	maxzoom: 19,
	attribution: '&copy; <a href="https://www.openstreetmap.org/copyright" target="_blank" rel="noopener">OpenStreetMap</a> contributors'
};

/* (in a function: the names are in the page's language, so they are made
 * again once its translations are in - see staticTables) */
var THEMES;
function themeTable() {
	THEMES = {
		midnight: {
			label: _('Midnight (black & grey)'),
			dark: true,
			ui: { 'bg': '#0e0f11', 'panel': '#16171a', 'border': '#2a2b30', 'text': '#e4e4e7', 'muted': '#8b8f97',
			      'btn': '#1f2024', 'hover': '#1d1e22', 'accent': '#d4d4d8', 'accent-text': '#111214' },
			overlay: { circle: '#d4d4d8', circleSel: '#ffffff', circleFill: 0.12, allowed: '#22c55e', blocked: '#ef4444', unknown: '#6b7280' },
			map: { land: '#1b1c1f', water: '#0b0b0c', landuse: '#1f2023', road: '#2c2d32', building: '#242529',
			       border: '#4b4d53', label: '#dcdfe5', waterLabel: '#a9b0bc', halo: '#0b0b0c' },
			raster: { 'raster-saturation': -1, 'raster-brightness-min': 0.3, 'raster-brightness-max': 0.04 }
		},
		satellite: {
			label: _('Satellite'),
			dark: true,
			satellite: true,
			ui: { 'bg': '#0e0f11', 'panel': '#16171a', 'border': '#2a2b30', 'text': '#e4e4e7', 'muted': '#8b8f97',
			      'btn': '#1f2024', 'hover': '#1d1e22', 'accent': '#fbbf24', 'accent-text': '#111214' },
			overlay: { circle: '#fbbf24', circleSel: '#fde68a', circleFill: 0.18, allowed: '#39e75f', blocked: '#ff4433', unknown: '#9ca3af' },
			map: null,
			/* the imagery's own sea where the world ends: past Sentinel-2's reach (84
			   degrees north) EOX fills the Arctic with flat sea, #121f37 to #172845
			   around the world - this is about its average - and the open ocean along
			   the date line is close to it too (a dark fallback there before: beside
			   the panel the photo ended in a hard line under a band of other blue) */
			sea: '#15233e',
			/* around the globe: a grey a little lighter than the other dark styles',
			   so the photo's sea at the globe's edge stands out from it too */
			space: '#393a3d',
			raster: null
		},
		light: {
			label: _('Light'),
			dark: false,
			ui: { 'bg': '#ffffff', 'panel': '#f7f8fa', 'border': '#dfe3e8', 'text': '#1f2328', 'muted': '#5d6470',
			      'btn': '#ffffff', 'hover': '#eef2f7', 'accent': '#3273dc', 'accent-text': '#ffffff',
			      'warn': '#a14a06', 'bad': '#b5121b', 'good': '#166b36', 'link': '#2563c4' },
			overlay: { circle: '#2563eb', circleSel: '#1e40af', circleFill: 0.12, allowed: '#1f9d55', blocked: '#d33a3a', unknown: '#9ca3af' },
			map: null,
			names: { water: '#2d4784', path: '#626262' },   /* (the basemap's own are too pale to read) */
			sea: '#c2c8ca',                     /* (the basemap's own sea) */
			raster: null
		}
	};
	/* (allowed and blocked servers in each style's own colours - green and red
	   where the style has them, otherwise its nearest pair that still reads as
	   "go" and "stop": pink in space, amber on the green screen, mint
	   and lightning orange in the storm) */
	THEMES.galaxy = {
		label: _('Galaxy'),
		dark: true,
		fx: 'galaxy',
		ui: { 'bg': '#0a0718', 'panel': '#120d29', 'border': '#2b2152', 'text': '#ece9ff', 'muted': '#9a90c7',
		      'btn': '#1a1438', 'hover': '#211a46', 'accent': '#a78bfa', 'accent-text': '#0a0718' },
		overlay: { circle: '#fcd34d', circleSel: '#fef3c7', circleFill: 0.14, allowed: '#34d399', blocked: '#f472b6', unknown: '#8b86b0' },
		map: { land: '#1b1440', water: '#05031a', landuse: '#211850', road: '#2f2468', building: '#271d5a',
		       border: '#7c5cff', label: '#e4dcff', waterLabel: '#aea1ff', halo: '#05031a' },
		raster: { 'raster-hue-rotate': 250, 'raster-saturation': -0.2, 'raster-brightness-min': 0.05, 'raster-brightness-max': 0.3 }
	};
	/* a neon city at night: violet-black land, magenta coastlines, cyan names
	   glowing; a skyline on the horizon whose lights go off and on, a grid floor
	   rolling towards it, neon rain, a scan band, glitches, a
	   HUD frame and prompt */
	THEMES.cyberpunk = {
		label: _('Cyberpunk (neon)'),
		dark: true,
		fx: 'cyberpunk',
		ui: { 'bg': '#07050f', 'panel': '#0e0a1c', 'border': '#2d1f52', 'text': '#e9e6ff', 'muted': '#9a8fc9',
		      'btn': '#151030', 'hover': '#1c1540', 'accent': '#ff2bd6', 'accent-text': '#0b0616' },
		overlay: { circle: '#00f0ff', circleSel: '#b5fbff', circleFill: 0.13, allowed: '#b6ff3b', blocked: '#ff3864', unknown: '#7a70a3' },
		map: { land: '#130b26', water: '#05030c', landuse: '#180e31', road: '#2b1856', building: '#1e1140',
		       border: '#b13cff', label: '#a6fbff', waterLabel: '#bda6ff', halo: '#05030c', glow: '#062b3d',
		       coast: '#ff2bd6' },
		raster: { 'raster-hue-rotate': 265, 'raster-saturation': -0.25, 'raster-brightness-min': 0.04, 'raster-brightness-max': 0.32 }
	};
	/* a thunderstorm: slate land, clouds drifting over, slanting rain, lightning now and then */
	THEMES.storm = {
		label: _('Storm'),
		dark: true,
		fx: 'storm',
		ui: { 'bg': '#0b0f14', 'panel': '#111821', 'border': '#24313f', 'text': '#e3ebf3', 'muted': '#8fa1b3',
		      'btn': '#16202b', 'hover': '#1b2734', 'accent': '#7cc4ff', 'accent-text': '#0b0f14' },
		overlay: { circle: '#ffe066', circleSel: '#fff3b0', circleFill: 0.12, allowed: '#6ee7b7', blocked: '#ff7a45', unknown: '#7b8794' },
		map: { land: '#18212b', water: '#0a0e13', landuse: '#1c2631', road: '#2a3644', building: '#222d39',
		       border: '#6b7f94', label: '#f3f8fd', waterLabel: '#aac1d6', halo: '#0a0e13' },
		raster: { 'raster-saturation': -0.8, 'raster-brightness-min': 0.15, 'raster-brightness-max': 0.3 }
	};
	/* an old arcade screen: navy pixels, yellow names in capitals, twinkling pixel stars - and a drone to shoot down for points */
	THEMES.arcade = {
		label: _('Retro arcade'),
		dark: true,
		fx: 'arcade',
		ui: { 'bg': '#0a0a12', 'panel': '#11111c', 'border': '#2a2a44', 'text': '#f4f4ff', 'muted': '#9a9ac0',
		      'btn': '#181828', 'hover': '#1f1f33', 'accent': '#ffd400', 'accent-text': '#0a0a12' },
		overlay: { circle: '#00e5ff', circleSel: '#b8f7ff', circleFill: 0.12, allowed: '#39ff14', blocked: '#ff2d55', unknown: '#6b6b8a' },
		map: { land: '#14142a', water: '#06060f', landuse: '#18183a', road: '#26264d', building: '#1d1d40',
		       border: '#5b5bff', label: '#ffd400', waterLabel: '#a8a8ff', halo: '#06060f', upper: true },
		raster: { 'raster-hue-rotate': 220, 'raster-saturation': -0.5, 'raster-brightness-min': 0.06, 'raster-brightness-max': 0.3 }
	};
	/* an old sea chart: parchment, faded sea, a compass rose and its lines */
	THEMES.pirate = {
		label: _('Treasure map (pirate)'),
		dark: false,
		fx: 'pirate',
		ui: { 'bg': '#f3e6c8', 'panel': '#efdfbb', 'border': '#c8ab77', 'text': '#3a2713', 'muted': '#7a5b38',
		      'btn': '#f8eed6', 'hover': '#ead5aa', 'accent': '#8a3b1e', 'accent-text': '#fff7e6',
		      'warn': '#93400a', 'bad': '#a80f18', 'good': '#166b36' },
		overlay: { circle: '#704e00', circleSel: '#a0700a', circleFill: 0.12, allowed: '#2e7d5b', blocked: '#b5121b', unknown: '#7d7d72' },
		map: { land: '#e8d2a1', water: '#a9bfb3', landuse: '#e2ca95', road: '#cdb07a', building: '#d9bf8a',
		       border: '#8a5a2b', label: '#231203', waterLabel: '#0f3038', halo: '#f2e3c0' },
		raster: { 'raster-saturation': -0.6, 'raster-hue-rotate': 25, 'raster-brightness-min': 0.25, 'raster-contrast': -0.1 }
	};
	/* a winter night: snow falling, a string of lights, names glowing like lit windows */
	THEMES.winter = {
		label: _('Winter holidays'),
		dark: true,
		fx: 'winter',
		ui: { 'bg': '#0c121b', 'panel': '#111a26', 'border': '#24344a', 'text': '#eaf2fb', 'muted': '#93a7bd',
		      'btn': '#172233', 'hover': '#1c2a3e', 'accent': '#d4353b', 'accent-text': '#ffffff',
		      'link': '#ff7b80' },
		overlay: { circle: '#7dd3fc', circleSel: '#e0f2fe', circleFill: 0.14, allowed: '#3ddc84', blocked: '#ff4d5e', unknown: '#8a9bb0' },
		map: { land: '#1b2636', water: '#0a1019', landuse: '#1f2c3e', road: '#2c3c53', building: '#243347',
		       border: '#86aed3', label: '#fff1cf', waterLabel: '#93b8da', halo: '#0a1019', glow: '#33230c' },
		raster: { 'raster-saturation': -0.7, 'raster-hue-rotate': 200, 'raster-brightness-min': 0.3, 'raster-brightness-max': 0.06 }
	};
	/* an old green-screen terminal: phosphor green, capital letters, scan lines,
	   a curved dark edge, a blinking prompt */
	THEMES.terminal = {
		label: _('Terminal (green screen)'),
		dark: true,
		fx: 'terminal',
		ui: { 'bg': '#020602', 'panel': '#041004', 'border': '#0f3a12', 'text': '#7dff8a', 'muted': '#3fae4c',
		      'btn': '#071a08', 'hover': '#0a240c', 'accent': '#33ff4d', 'accent-text': '#021003' },
		overlay: { circle: '#e6ffe6', circleSel: '#ffffff', circleFill: 0.12, allowed: '#33ff4d', blocked: '#ffb000', unknown: '#2f6b35' },
		map: { land: '#031103', water: '#010401', landuse: '#041504', road: '#0b3a0f', building: '#082c0b',
		       border: '#1fa82d', label: '#8dff98', waterLabel: '#4fcb5e', halo: '#010401', glow: '#04300b',
		       coast: '#29d93c', upper: true },
		raster: { 'raster-saturation': -1, 'raster-brightness-min': 0.2, 'raster-brightness-max': 0.02 }
	};
	/* space behind the map: its seas are see-through (back: what shows there, skyBack; glass:
	   how solid the land is). A blue nebula with a bright heart and dark gaps full of stars */
	THEMES.nebula = {
		label: _('Nebula (blue)'),
		dark: true,
		fx: 'nebula', back: 'nebula',
		ui: { 'bg': '#050916', 'panel': '#0a1024', 'border': '#20305c', 'text': '#eef4ff', 'muted': '#9aabd2',
		      'btn': '#121b3a', 'hover': '#19254d', 'accent': '#55acff', 'accent-text': '#04142b' },
		overlay: { circle: '#ffe27a', circleSel: '#fff5cf', circleFill: 0.14, allowed: '#3fe08a', blocked: '#ff5470', unknown: '#9aa6c4' },
		map: { land: '#080c1c', water: '#03050f', landuse: '#0b1024', road: '#1f2c55', building: '#16203f',
		       border: '#5d7fd2', label: '#ffffff', waterLabel: '#e2ecff', halo: '#03050f', coast: '#4a78d6', glass: 0.93 },
		raster: { 'raster-hue-rotate': 220, 'raster-saturation': -0.4, 'raster-brightness-min': 0.2, 'raster-brightness-max': 0.05 }
	};
	/* ...a spiral galaxy in purple and blue, turning slowly */
	THEMES.spiral = {
		label: _('Galaxy (purple & blue)'),
		dark: true,
		fx: 'spiral', back: 'spiral',
		ui: { 'bg': '#070719', 'panel': '#0e0e2a', 'border': '#2a2a5e', 'text': '#efefff', 'muted': '#a0a4d6',
		      'btn': '#17173c', 'hover': '#1f1f4e', 'accent': '#9a8cff', 'accent-text': '#0b0922' },
		overlay: { circle: '#fcd34d', circleSel: '#fef3c7', circleFill: 0.14, allowed: '#34d399', blocked: '#ff5fa2', unknown: '#8f8cc0' },
		map: { land: '#110e30', water: '#05041a', landuse: '#151238', road: '#2b2766', building: '#221e55',
		       border: '#726bf0', label: '#f8f7ff', waterLabel: '#e3e6ff', halo: '#05041a', coast: '#4d50c9', glass: 0.9 },
		raster: { 'raster-hue-rotate': 240, 'raster-saturation': -0.2, 'raster-brightness-min': 0.05, 'raster-brightness-max': 0.3 }
	};
	/* the polar night: a dark sea, Antarctica and Greenland in ice, penguins along the
	   Antarctic coast, icebergs, drifting snow - and the aurora over both ends of the world */
	THEMES.antarctica = {
		label: _('Antarctica (aurora)'),
		dark: true,
		fx: 'antarctica',
		ui: { 'bg': '#07131d', 'panel': '#0c1c29', 'border': '#1e3b50', 'text': '#e9f5fb', 'muted': '#8fb0c3',
		      'btn': '#122838', 'hover': '#183448', 'accent': '#5eead4', 'accent-text': '#04211d' },
		overlay: { circle: '#fde047', circleSel: '#fef9c3', circleFill: 0.12, allowed: '#4ade80', blocked: '#ff6b6b', unknown: '#8aa3b3' },
		map: { land: '#163042', water: '#06131d', landuse: '#1a3649', road: '#28495f', building: '#203e52',
		       border: '#5f93ae', label: '#f0f9ff', waterLabel: '#8fc3de', halo: '#06131d', ice: '#739cb4' },
		raster: { 'raster-saturation': -0.6, 'raster-hue-rotate': 180, 'raster-brightness-min': 0.3, 'raster-brightness-max': 0.06 }
	};
}
themeTable();
var THEME_ORDER = [ 'winter', 'midnight', 'satellite', 'light', 'galaxy', 'spiral', 'nebula', 'antarctica', 'cyberpunk', 'storm', 'arcade', 'pirate', 'terminal' ];

/* tiny seeded random numbers, so the stars and drips look the same on every visit */
function seeded(seed) {
	return function() { seed = (seed * 1103515245 + 12345) & 0x7fffffff; return seed / 0x7fffffff; };
}

/* a 512 px tile of stars, used as a repeating background */
function starTile(n, seed) {
	var r = seeded(seed), out = '<svg xmlns="http://www.w3.org/2000/svg" width="512" height="512">';
	for (var i = 0; i < n; i++) {
		var big = r() > 0.92;
		out += '<circle cx="' + (r() * 512).toFixed(1) + '" cy="' + (r() * 512).toFixed(1) + '" r="' + (big ? 1.3 + r() : 0.4 + r() * 0.6).toFixed(2) +
			'" fill="' + [ '#ffffff', '#c7d2fe', '#fde68a', '#bae6fd' ][Math.floor(r() * 4)] + '" opacity="' + (0.4 + r() * 0.6).toFixed(2) + '"/>';
	}
	return 'url("data:image/svg+xml,' + encodeURIComponent(out + '</svg>') + '")';
}

/* ---- Effects drawn on a canvas over the map, each thing at its place on it: the aurora,
   penguins. (A canvas of its own: the map is not drawn again for them) */

/* Where places are on the map now, flat or globe (null: no map yet). at(lon, lat, up) =
   [ x, y, in sight ], `up` px above the ground (on an endless map the one nearest its
   middle). The globe is as MapLibre draws it: seen by a camera H px above its middle (its
   field of view: 36.87 degrees), R px its radius, `rim` its edge on the screen. */
function mapPlaces(view, h) {
	var map = view.map, rad = Math.PI / 180, c, a, b, k, R, H, D, sc, cc;
	if (!map || !view.styleReady || typeof map.project !== 'function' || typeof map.getCenter !== 'function')
		return null;
	c = map.getCenter();
	if (!view.globe) {
		a = map.project([ 0, 0 ]); b = map.project([ 90, 0 ]); k = (b.x - a.x) / 90;
		return !(k > 0) ? null : { globe: false, world: k * 360, left: a.x - 180 * k, k: k, x: a.x, y: a.y, at: function(lon, lat, up) {
			var s = Math.sin(lat * rad);
			if (view.endless) lon += 360 * Math.round((c.lng - lon) / 360);
			return [ a.x + lon * k, a.y - k / rad * 0.5 * Math.log((1 + s) / (1 - s)) - (up || 0), true ];
		} };
	}
	a = map.project([ c.lng, c.lat ]); b = map.project([ c.lng, c.lat > 80 ? c.lat - 0.5 : c.lat + 0.5 ]);
	R = Math.sqrt(Math.pow(b.x - a.x, 2) + Math.pow(b.y - a.y, 2)) / (0.5 * rad); H = 1.5 * h;
	if (!(R > 0)) return null;
	D = 1 + H / R; sc = Math.sin(c.lat * rad); cc = Math.cos(c.lat * rad);
	return { globe: true, R: R, H: H, mid: [ a.x, a.y ], over: [ c.lng * rad, c.lat * rad ], rim: H / Math.sqrt(D * D - 1), at: function(lon, lat, up) {
		var l = (lon - c.lng) * rad, s = Math.sin(lat * rad), q = Math.cos(lat * rad), z = s * sc + q * cc * Math.cos(l), e = 1 + (up || 0) / R, f = H * e / (D - e * z);
		return [ a.x + f * q * Math.sin(l), a.y - f * (s * cc - q * sc * Math.cos(l)), e * z > 1 / D ];
	} };
}

/* A canvas over the map: painted `fps` times a second while the page is in sight (0: only
   when the map has moved), and at once when the map moves, so that everything keeps its
   place. scale: its pixels to a point - a fraction for soft things. Without motion, where the
   system asks for that. paint(g, seconds, width, height, places) - with paint.gl: g is WebGL 2;
   with paint.fixed: a picture that stays where it is when the map moves (`scale` a function of
   its size), drawn only once without a graphics chip; paint.now(): what it shows now */
function mapCanvas(view, scale, fps, paint) {
	var c = E('canvas', { 'class': 'lf-fx-canvas' }), g = paint.gl ? c.getContext('webgl2', { antialias: false, depth: false }) : c.getContext('2d'), start = window.performance.now(), last = 0, seen = false, map = null, was = '';
	var still = !!(window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches) || !!(paint.fixed && g && softwareGl(c));
	function draw() {
		var w = c.clientWidth, h = c.clientHeight, k = paint.fixed ? scale(w, h) : scale, W = Math.round(w * k), H = Math.round(h * k), places = w > 0 && h > 0 && (paint.fixed || mapPlaces(view, h));
		if (!places || !g)
			return;
		if (c.width !== W || c.height !== H) { c.width = W; c.height = H; }
		if (!paint.gl) {
			g.setTransform(1, 0, 0, 1, 0, 0);
			g.globalAlpha = 1; g.globalCompositeOperation = 'source-over';
			g.clearRect(0, 0, W, H);
			g.setTransform(W / w, 0, 0, H / h, 0, 0);
		}
		/* (as if it had been going for a while) */
		paint(g, still ? 7 : 20 + (window.performance.now() - start) / 1000, w, h, places);
	}
	function moved() { if (c.isConnected) draw(); }
	function follow(m) {
		if (map && typeof map.off === 'function') map.off('move', moved);
		map = m;
		if (map && !paint.fixed && typeof map.on === 'function') map.on('move', moved);
	}
	function tick() {
		var t = window.performance.now(), p, now;
		if (c.isConnected) seen = true;
		else if (seen || t - start > 5000) { follow(null); if (paint.gl && g) letGo(g); return; }
		window.requestAnimationFrame(tick);
		if (view.map !== map) follow(view.map);
		if (t - last < 1000 / (still || !fps ? 4 : fps) - 3)
			return;
		last = t;
		if (still || !fps) {
			p = map && view.styleReady && typeof map.getCenter === 'function' && [ map.getCenter(), map.project([ 0, 0 ]) ];
			now = paint.fixed ? paint.now() : p ? [ p[0].lng, p[0].lat, p[1].x, p[1].y, c.clientWidth, c.clientHeight, !!view.globe ].join() : '';
			if (now === was) return;
			was = now;
		}
		draw();
	}
	/* (lost, when the graphics chip starts anew: drawn again once it is back) */
	if (paint.gl) c.addEventListener('webglcontextlost', function(ev) { ev.preventDefault(); });
	window.requestAnimationFrame(tick);
	return c;
}
/* a canvas as fine as the screen, for things with edges */
function fineScale() { return Math.min(2, window.devicePixelRatio || 1); }

/* a program for the graphics chip; WebGL 2 let go again (a browser has room for only a few) */
function glProgram(gl, vertex, fragment) {
	var pr = gl.createProgram();
	[ [ gl.VERTEX_SHADER, vertex ], [ gl.FRAGMENT_SHADER, fragment ] ].forEach(function(p) {
		var x = gl.createShader(p[0]);
		gl.shaderSource(x, '#version 300 es\nprecision highp float;' + p[1]); gl.compileShader(x); gl.attachShader(pr, x);
	});
	gl.linkProgram(pr);
	return pr;
}
function glReady(gl, pr) {
	if (!gl.getProgramParameter(pr, gl.LINK_STATUS))
		throw new Error(gl.getProgramInfoLog(pr) || 'no program (' + gl.getError() + ')');
	gl.useProgram(pr);
}
function letGo(gl) {
	var x = gl.getExtension('WEBGL_lose_context');
	if (x) x.loseContext();
}

/* The aurora: curtains of light where it really is - on the ring round each magnetic pole
   (67 degrees of magnetic latitude): over Canada, Iceland and Norway in the north, and
   between Antarctica and Australia in the south, which is the north's mirror image. Each
   curtain wanders about on its ring, lights up and fades in long stretches, and is made of
   fine upright rays. The graphics chip draws them: each curtain is a strip of columns along
   its ring; its first program works out where each column stands, how high and how bright it is.
   N: smooth noise, 0 to 1, from a row of random numbers: `l` of them from `o` on, round and round */
var AURORA_RINGS = [ [ 5, 10 ], [ 17, 36 ], [ 29, 90 ], [ 41, 240 ], [ 59, 620 ], [ 71, 12 ] ];
var AURORA_AT = 'uniform sampler2D n;uniform float t,S,j,much,top,more;uniform vec2 size,lon;uniform vec4 at;uniform vec2 over;out vec2 p;out float v,a,k,near;const float r=.017453293;' +
	'float N(float o,float l,float x){float i=floor(x),f=x-i,q;f=f*f*(3.-2.*f);i-=l*floor((i+.5)/l);q=i+1.>l-.5?0.:i+1.;return mix(texelFetch(n,ivec2(int(o+i),0),0).r,texelFetch(n,ivec2(int(o+q),0),0).r,f);}' +
	/* how bright a curtain is there: stretches of light that move along it */
	'float B(float u,float q){float e=clamp((N(0.,10.,u*10.+q*2.7+t*.022*(mod(q,2.)>.5?-1.:1.))-.24)/.42,0.,1.);return e*e*(3.-2.*e);}' +
	/* the latitude of a magnetic latitude (the magnetic pole: 80.7 north, 72.7 west) */
	'float L(float m,float l){float b=cos(80.7*r)*cos((l+72.7)*r),c=sin(80.7*r);return (asin(sin(m*r)/sqrt(c*c+b*b))-atan(b/c))/r;}' +
	'void main(){float i=float(gl_VertexID/2),up=float(gl_VertexID&1),l=lon.x+i*lon.y,u=(l+180.)/360.,o=S<0.?5.:0.,m=66.,e,h,b,s,c,z;v=up;' +
	'if(j<2.5){m=67.+(j-1.)*2.3+4.4*(N(10.,36.,u*36.+t*.05*(j-1.4)+j*7.)-.5)+1.7*(N(46.,90.,u*90.-t*.11+j*11.)-.5);e=B(u,j+o);}else e=(B(u,o)+B(u,o+1.)+B(u,o+2.))/3.;' +
	'float r1=N(136.,240.,u*240.*more+t*.32*(j-1.3)+j*50.),r2=N(376.,620.,u*620.*more-t*.5+j*90.);k=N(996.,12.,u*12.+j*3.+t*.03);' +
	'h=top*(j>2.5?1.25:(.42+.58*N(10.,36.,u*36.-t*.08+j*19.))*(.62+.38*r1))*up;a=much*e*(j>2.5?.42:(.16+.84*r1*r1)*(.62+.38*r2)*.8);' +
	'b=(S>0.?L(m,l):-L(m,l+180.))*r;s=sin(b);c=cos(b);near=1.;' +
	/* on the flat map; on the globe (as in mapPlaces) */
	'if(at.w<=0.)p=vec2(at.x+l*at.z,at.y-at.z/r*.5*log((1.+s)/(1.-s))-h);' +
	'else{l=l*r-over.x;b=sin(over.y);e=cos(over.y);z=s*b+c*e*cos(l);float E=1.+h/at.z,D=1.+at.w/at.z,f=at.w*E/(D-E*z);p=at.xy+f*vec2(c*sin(l),-(s*e-c*b*cos(l)));near=z>1./D?1.:0.;}' +
	'gl_Position=vec4(p.x/size.x*2.-1.,1.-p.y/size.y*2.,0,1);}';
/* its colours on the way up; what stands behind the globe shows above its edge only */
var AURORA_LIGHT = 'uniform sampler2D c;uniform float j;uniform vec3 rim;in vec2 p;in float v,a,k,near;out vec4 o;' +
	'void main(){float A=a;if(rim.z>0.&&near<.5)A*=smoothstep(-1.,1.,distance(p,rim.xy)-rim.z);' +
	'o=A*(j>2.5?texture(c,vec2(v,.8333)):(1.-.8*k)*texture(c,vec2(v,.1667))+k*texture(c,vec2(v,.5)));}';
var AURORA_COLORS = [ [ [ 0, 'rgba(120,255,190,0)' ], [ .02, 'rgba(170,255,205,.5)' ], [ .06, 'rgba(110,255,175,1)' ], [ .2, 'rgba(48,238,150,.74)' ],
		[ .44, 'rgba(30,196,170,.38)' ], [ .7, 'rgba(64,120,235,.15)' ], [ 1, 'rgba(110,70,220,0)' ] ],
	[ [ 0, 'rgba(255,90,190,0)' ], [ .02, 'rgba(255,120,205,.55)' ], [ .07, 'rgba(150,255,205,.9)' ], [ .24, 'rgba(56,205,215,.62)' ],
		[ .48, 'rgba(112,112,255,.44)' ], [ .74, 'rgba(176,84,255,.24)' ], [ 1, 'rgba(200,60,230,0)' ] ],
	[ [ 0, 'rgba(40,230,150,0)' ], [ .3, 'rgba(46,235,155,.5)' ], [ .55, 'rgba(40,190,190,.32)' ], [ 1, 'rgba(90,80,230,0)' ] ] ];
/* (north, south: how bright) */
function auroraPaint(north, south) {
	var u = null, failed = false;
	function picture(gl, unit, put) {
		gl.activeTexture(gl.TEXTURE0 + unit); gl.bindTexture(gl.TEXTURE_2D, gl.createTexture()); put();
		[ [ gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE ], [ gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE ], [ gl.TEXTURE_MIN_FILTER, unit ? gl.LINEAR : gl.NEAREST ], [ gl.TEXTURE_MAG_FILTER, unit ? gl.LINEAR : gl.NEAREST ] ]
			.forEach(function(x) { gl.texParameteri(gl.TEXTURE_2D, x[0], x[1]); });
	}
	function make(gl) {
		var pr = glProgram(gl, AURORA_AT, AURORA_LIGHT), noise = [], c = document.createElement('canvas'), g;
		glReady(gl, pr);
		u = {};
		[ 'n', 't', 'S', 'j', 'much', 'top', 'more', 'size', 'lon', 'at', 'over', 'c', 'rim' ].forEach(function(k) { u[k] = gl.getUniformLocation(pr, k); });
		AURORA_RINGS.forEach(function(x) { for (var r = seeded(x[0]), i = 0; i < x[1]; i++) noise.push(r()); });
		picture(gl, 0, function() { gl.texImage2D(gl.TEXTURE_2D, 0, gl.R32F, noise.length, 1, 0, gl.RED, gl.FLOAT, new Float32Array(noise)); });
		c.width = 128; c.height = 3; g = c.getContext('2d');
		AURORA_COLORS.forEach(function(stops, y) {
			var l = g.createLinearGradient(0, 0, 128, 0);
			stops.forEach(function(s) { l.addColorStop(s[0], s[1]); });
			g.fillStyle = l; g.fillRect(0, y, 128, 1);
		});
		picture(gl, 1, function() { gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, true); gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, c); });
		gl.uniform1i(u.n, 0); gl.uniform1i(u.c, 1);
		gl.enable(gl.BLEND); gl.blendFunc(gl.ONE, gl.ONE);   /* (light upon light) */
	}
	function paint(gl, t, w, h, P) {
		/* (a column every 3 px - on the flat map from side to side, on past the world's ends: the ring has none) */
		var cols = P.globe ? 720 : Math.ceil(w / 3) + 3, step = P.globe ? .5 : 3 / P.k, j;
		if (failed || gl.isContextLost()) { u = null; return; }
		try { if (!u) make(gl); }
		catch (e) { failed = true; noteError('aurora', e && (e.message || e)); return; }
		gl.viewport(0, 0, gl.drawingBufferWidth, gl.drawingBufferHeight);
		gl.clear(gl.COLOR_BUFFER_BIT);
		gl.uniform1f(u.t, t % 36000); gl.uniform2f(u.size, w, h);
		gl.uniform1f(u.top, P.globe ? Math.min(P.R * .17, P.H * .15) : Math.max(46, Math.min(288, h * .21, P.world * .19)));
		/* (zoomed in, as many rays more on the ring: they stay as fine on the screen) */
		gl.uniform1f(u.more, P.globe ? 1 : Math.pow(2, Math.max(0, Math.round(.8 * Math.log(P.world / 1800) / Math.LN2))));
		gl.uniform2f(u.lon, P.globe ? -180 : -P.left / P.k - 180 - step, step);
		if (P.globe) { gl.uniform4f(u.at, P.mid[0], P.mid[1], P.R, P.H); gl.uniform2f(u.over, P.over[0], P.over[1]); gl.uniform3f(u.rim, P.mid[0], P.mid[1], P.rim); }
		else { gl.uniform4f(u.at, P.x, P.y, P.k, 0); gl.uniform3f(u.rim, 0, 0, 0); }
		[ [ 1, north ], [ -1, south ] ].forEach(function(s) {
			gl.uniform1f(u.S, s[0]); gl.uniform1f(u.much, s[1]);
			/* (three curtains, and the haze behind them) */
			for (j = 0; j < 4; j++) { gl.uniform1f(u.j, j); gl.drawArrays(gl.TRIANGLE_STRIP, 0, 2 * cols + 2); }
		});
	}
	paint.gl = true;
	return paint;
}

/* ---- Antarctica */

/* its coast from 14 degrees west to 162 east, a point every 8 degrees: where the penguins walk */
var ICE_COAST = [ -72.8, -70.7, -71, -70.4, -70.5, -70.6, -68.9, -68.2, -66.8, -67.4, -68.6, -68.6, -67, -66.7, -66.4, -66.6, -66.5, -66.4, -66.3, -67, -68.2, -69.2, -70.7 ];
function iceEdge(lon) {
	var x = Math.max(0, Math.min(ICE_COAST.length - 1.001, (lon + 14) / 8)), i = Math.floor(x);
	return ICE_COAST[i] + (ICE_COAST[i + 1] - ICE_COAST[i]) * (x - i);
}
/* icebergs, and lines of penguins, each walking to and fro along a stretch of the coast */
function polarPaint() {
	var was = 0, bergs = [ [ -34, -63.5, 1.1 ], [ 12, -62.5, .8 ], [ 38, -60, 1.25 ], [ 66, -62.8, .7 ], [ 88, -60.5, 1 ], [ 118, -62.6, .85 ], [ 148, -61.5, 1.2 ], [ -96, -66, .9 ],
		[ -128, -68, 1.15 ], [ -160, -66, .8 ], [ 172, -65, .75 ] ];
	/* (from, to: degrees; how many) */
	var lines = [ [ 2, 27, 4 ], [ 41, 65, 5 ], [ 80, 112, 4 ], [ 119, 151, 3 ] ].map(function(l, i) {
		return { a: l[0], b: l[1], n: l[2], s: (l[1] - l[0]) * (.35 + i * .37 % 1), step: i * 2, stop: 0, slide: 0, next: 5 + i * 4, look: 1 };
	});
	function ell(g, x, y, rx, ry, a, col) { g.fillStyle = col; g.beginPath(); g.ellipse(x, y, rx, ry, a, 0, 2 * Math.PI); g.fill(); }
	function shape(g, col, p) { g.fillStyle = col; g.beginPath(); p.forEach(function(q, i) { if (i) g.lineTo(q[0], q[1]); else g.moveTo(q[0], q[1]); }); g.closePath(); g.fill(); }
	/* a penguin, its feet at 0,0, s px high, looking d (-1: left); step: where it is in its waddle (null: it stands); on its belly */
	function bird(g, s, d, step, slide) {
		var wag = slide || step === null ? 0 : Math.sin(step);
		if (slide) { g.translate(0, -.2 * s); g.rotate(d * 1.45); g.translate(0, .42 * s); }
		else {
			ell(g, -.12 * s, -.02 * s - Math.max(0, wag) * .06 * s, .13 * s, .05 * s, 0, '#ff9f1c');
			ell(g, .12 * s, -.02 * s - Math.max(0, -wag) * .06 * s, .13 * s, .05 * s, 0, '#ff9f1c');
			g.rotate(wag * .13);
		}
		ell(g, -.25 * s, -.46 * s, .07 * s, .24 * s, .28 + wag * .2, '#0b1220');
		ell(g, .25 * s, -.46 * s, .07 * s, .24 * s, -.28 + wag * .2, '#0b1220');
		ell(g, 0, -.45 * s, .27 * s, .42 * s, 0, '#101a2c');
		ell(g, d * .05 * s, -.4 * s, .19 * s, .34 * s, 0, '#f6fbff');
		ell(g, d * .02 * s, -.84 * s, .17 * s, .16 * s, 0, '#101a2c');
		ell(g, -d * .02 * s, -.73 * s, .1 * s, .06 * s, -d * .5, '#ffc53d');
		shape(g, '#ff9f1c', [ [ d * .15 * s, -.9 * s ], [ d * .34 * s, -.83 * s ], [ d * .15 * s, -.79 * s ] ]);
		ell(g, d * .08 * s, -.88 * s, .032 * s, .032 * s, 0, '#ffffff');
	}
	function berg(g, s, k) {
		var top = [ -.1 * s, (k % 2 ? -1.05 : -.72) * s ];
		shape(g, '#e8f6ff', [ [ -1.1 * s, 0 ], [ -.9 * s, -.42 * s ], [ -.38 * s, -.62 * s ], top, [ .42 * s, -.6 * s ], [ .86 * s, -.4 * s ], [ 1.1 * s, 0 ] ]);
		shape(g, '#9fcbe4', [ [ 1.1 * s, 0 ], [ .86 * s, -.4 * s ], [ .42 * s, -.6 * s ], top, [ .12 * s, -.3 * s ], [ -.06 * s, 0 ] ]);
		ell(g, 0, .06 * s, 1.3 * s, .16 * s, 0, 'rgba(120,200,235,.28)');
	}
	return function(g, t, w, h, P) {
		var dt = Math.max(0, Math.min(.2, t - was)), s = Math.max(16, Math.min(31, h * .0235)), few = !P.globe && P.world < 900, k = P.globe ? P.R * Math.PI / 180 * .36 : P.world / 360;
		was = t;
		/* drawn upright on the ground there (on the globe: away from its middle) */
		function stand(lon, lat, draw) {
			var p = P.at(lon, lat), u;
			if (!p[2] || p[0] < -30 || p[0] > w + 30 || p[1] < -30 || p[1] > h + 40) return;
			g.save(); g.translate(p[0], p[1]);
			if (P.globe) { u = P.at(lon, lat, 12); g.rotate(Math.atan2(u[0] - p[0], p[1] - u[1])); }
			draw(); g.restore();
		}
		bergs.forEach(function(b, i) {
			if (few && i % 3) return;   /* (a small map: not one beside the other) */
			stand(b[0] + 3 * Math.sin(t * .012 + i * 2), b[1], function() { g.translate(0, Math.sin(t * .9 + i * 1.9) * 1.1); berg(g, b[2] * s * .62, i); });
		});
		lines.forEach(function(l) {
			var L = l.b - l.a, n = few ? 2 : l.n, i, v, way, at;
			if (l.stop > 0) l.stop -= dt;
			else {
				l.slide = Math.max(0, l.slide - dt);
				l.s += dt * (l.slide ? 20 : 6.5) / k; l.step += dt * 8.5;
				/* now and then they stop and look about, or go on on their bellies */
				if ((l.next -= dt) < 0) { l.next = 7 + Math.random() * 12; if (Math.random() < .3) l.slide = 2.6; else { l.stop = 1.5 + Math.random() * 2.5; l.look = Math.random() < .5 ? -1 : 1; } }
			}
			/* (each the same way as the one before it, a little later; the last one is a chick) */
			for (i = n - 1; i >= 0; i--) {
				v = l.s - i * s * .78 / k; v = ((v % (2 * L)) + 2 * L) % (2 * L); way = v < L ? 1 : -1; at = l.a + (v < L ? v : 2 * L - v);
				stand(at, iceEdge(at) - .75, function() { bird(g, s * (i === n - 1 && n > 3 ? .7 : 1 - (i % 3) * .05), l.stop > 0 && i % 2 ? way * l.look : way, l.stop > 0 ? null : l.step + i * 1.3, l.slide > 0); });
			}
		});
	};
}

/* ---- Backdrops: pictures of space behind the map, made in the browser (nothing to load).
   Each is a program for the graphics chip that gives every point (uv) its colour; it is painted
   once, and then livePaint sets it in motion */
var SKY_NOISE = 'float h(vec2 p){p=fract(p*vec2(123.34,456.21));p+=dot(p,p+45.32);return fract(p.x*p.y);}' +
	'float n(vec2 p){vec2 i=floor(p),f=fract(p);f=f*f*f*(f*(f*6.-15.)+10.);return mix(mix(h(i),h(i+vec2(1,0)),f.x),mix(h(i+vec2(0,1)),h(i+vec2(1,1)),f.x),f.y);}' +
	'float fbm(vec2 p){float a=.5,s=0.;for(int i=0;i<7;i++){s+=a*n(p);p=mat2(1.6,1.2,-1.2,1.6)*p+3.7;a*=.5;}return s;}' +
	'float ridge(vec2 p){float a=.5,s=0.;for(int i=0;i<6;i++){s+=a*(1.-abs(2.*n(p)-1.));p=mat2(1.6,1.2,-1.2,1.6)*p+5.1;a*=.5;}return s;}' +
	'float rmf(vec2 p){float s=0.,a=.55,w=1.;for(int i=0;i<7;i++){float v=1.-abs(2.*n(p)-1.);v*=v*w;w=clamp(v*1.9,0.,1.);s+=v*a;p=mat2(1.6,1.2,-1.2,1.6)*p+5.1;a*=.52;}return s;}' +
	/* stars: one in some of the cells of a grid */
	'float stars(vec2 p,float often,float big){vec2 i=floor(p),f=fract(p);float a=h(i+7.3),s=h(i+2.1);vec2 c=vec2(h(i+4.7),h(i+9.1))*.7+.15;float d=length(f-c);return step(1.-often,a)*exp(-d*d*big/(.15+s*s))*(.35+.65*s);}';
/* a spiral galaxy, seen from above: a white-violet heart, two great arms in blue and purple
   with dust along them, clouds where stars are born, and its stars. See-through where it ends */
var SKY_SPIRAL = 'vec2 p=uv*2.-1.;float r=length(p),t=atan(p.y,p.x),w=log(r+.045)*3.3,q=fbm(p*2.6+4.);' +
	'float a=2.*(t-w)+q*2.6,m=pow(.5+.5*cos(a),2.1),m2=pow(.5+.5*cos(2.*a+1.9+q*2.),3.);' +
	'vec2 sp=vec2(cos(w),sin(w));vec2 g=mat2(sp.x,-sp.y,sp.y,sp.x)*p;' +
	'float cl=fbm(g*5.5+9.),fi=ridge(g*9.+3.),I=(m+.3*m2)*exp(-r*2.05)*(.25+1.5*cl*cl*2.)*(.62+.62*fi);' +
	'float side=smoothstep(-.35,.45,sin(a*.5+q*2.)+.55*(cl-.5));' +
	'vec3 blue=vec3(.16,.42,1.),violet=vec3(.60,.20,1.),pink=vec3(1.,.36,.93);' +
	'vec3 c=mix(violet,blue,clamp(side*.75+smoothstep(.2,.85,r)*.45,0.,1.))*I*3.1;' +
	'c+=mix(violet,blue,smoothstep(.1,.6,r))*exp(-r*3.1)*.34*(.6+.8*cl);' +
	'float d=pow(.5+.5*cos(a+1.25),5.)*smoothstep(.05,.2,r)*smoothstep(1.,.5,r);c*=1.-.8*d*smoothstep(.3,.7,fi*.6+cl*.5);' +
	'c+=pink*smoothstep(.60,.80,fbm(g*16.+21.))*m*exp(-r*2.2)*1.9;' +
	'c+=vec3(1.,.88,1.)*(exp(-r*r*330.)*1.2+exp(-r*19.)*.6)+vec3(.70,.46,1.)*exp(-r*7.5)*.5;' +
	'float s=stars(g*70.,.35,26.)*1.1+stars(g*130.,.4,20.)*.7;c+=mix(vec3(.75,.85,1.),vec3(1.,.8,1.),h(floor(g*70.)))*s*(m*.9+.22)*exp(-r*1.5)*1.5;' +
	'c*=smoothstep(1.,.62,r);c=1.-exp(-c*1.25);o=vec4(c,clamp(max(c.r,max(c.g,c.b))*1.1,0.,1.));';
/* deep space behind it: midnight blue and violet, faint clouds */
var SKY_DEEP = 'vec2 p=(uv-.5)*vec2(size.x/size.y,1.);float a=fbm(p*1.7+2.),b=fbm(p*1.7+vec2(5.2,1.3)+1.6*a),k=fbm(p*3.+3.*b);' +
	'vec3 c=vec3(.012,.012,.045);c+=vec3(.04,.11,.40)*smoothstep(.30,.85,b)*1.0;c+=vec3(.24,.06,.46)*smoothstep(.36,.8,a)*.8*(.4+k);c*=.6+.8*k;o=vec4(c,1.);';
/* a blue nebula: soft clouds in blue and some violet, thin glowing strands, a bright heart
   low in the Indian Ocean, a touch of magenta, dark gaps full of stars */
var SKY_DREAM = 'vec2 A=vec2(size.x/size.y,1.),p=(uv-.5)*A,H=vec2(.1925,-.0867),P=(p-H)*2.35+vec2(76.526,5.943);' +
	'vec2 q=vec2(fbm(P*1.15+1.),fbm(P*1.15+8.3))-.5,r=vec2(fbm(P*2.1+2.4*q+3.1),fbm(P*2.1+2.4*q+11.7))-.5,W=P+1.25*q+.6*r;' +
	'vec2 u=normalize(vec2(.93,.37)),v=p-H;float s=dot(v,u),d=dot(v,vec2(-u.y,u.x))+.42*q.x+.16*r.y;' +
	'float band=exp(-d*d*60.),heart=exp(-dot(v,v)*34.),near=exp(-dot(v,v)*7.);' +
	'float cl=fbm(W*1.75),fi=fbm(W*5.3+2.*r+9.),st=rmf(W*2.0+1.2*r+4.),st2=rmf(W*3.7-1.5*q+17.);' +
	'float B=smoothstep(.62,.44,fbm(P*.75+vec2(20.,3.))),C=smoothstep(.56,.74,fbm(P*.85+vec2(41.,12.))-.08*p.x);' +
	'float full=smoothstep(.40,.72,fbm(P*.72+30.)+.24*band+.10*near),body=smoothstep(.34,.86,cl+.13*band);' +
	'vec3 c=vec3(.007,.006,.026)+vec3(.055,.035,.20)*smoothstep(.2,.8,cl)*(.35+.65*full);' +
	'vec3 hue=mix(vec3(.17,.12,.74),vec3(.03,.19,.80),B);hue=mix(hue,vec3(.46,.07,.50),C*(1.-near)*.75);hue=mix(hue,vec3(.13,.27,.95),clamp(band*.7,0.,1.));' +
	'c+=hue*body*full*(.16+1.5*fi*fi*1.9)*1.0;' +
	'c+=mix(mix(vec3(.40,.32,1.),vec3(.10,.46,1.),B),vec3(.86,.20,.78),C*.8)*(pow(st,3.2)*1.8+pow(st2,3.6)*1.5)*(.10+full)*.95;' +
	'c+=vec3(1.,.30,.34)*C*(1.-near)*pow(smoothstep(.45,.95,st*.75+fi*.55),2.4)*full*.8;' +
	'c+=vec3(.42,.34,1.)*band*exp(-s*s*7.)*(.10+1.2*fi*fi*1.6)*.70+vec3(.25,.85,1.)*(B*.8+.2)*(band*.8+.25*full)*pow(st2,3.)*.75;' +
	'c+=vec3(.16,.50,1.)*heart*(.08+1.*smoothstep(.36,.90,fi+.35*st))*.62+vec3(.80,.92,1.)*exp(-dot(v,v)*230.)*.55;' +
	'float du=smoothstep(.47,.70,fbm(W*2.5+r*1.6+30.));c*=1.-.86*du*(1.-.45*heart);' +
	'c=1.-exp(-c*1.28);float lu=dot(c,vec3(.3,.55,.15));c=max(vec3(0.),mix(vec3(lu),c,1.34));' +
	'o=vec4(c,clamp((pow(st,3.2)*1.8+pow(st2,3.6)*1.5)*(.10+full)*(1.-.86*du),0.,1.));';

/* The globe on such a backdrop: a dark glass ball with a thin bright edge */
function glassBall(edge) {
	return function(g, t, w, h, P) {
		var l;
		if (!P.globe) return;
		l = g.createRadialGradient(P.mid[0], P.mid[1], P.rim * .2, P.mid[0], P.mid[1], P.rim);
		l.addColorStop(0, 'rgba(3,3,14,.62)'); l.addColorStop(.8, 'rgba(3,3,14,.5)'); l.addColorStop(1, 'rgba(6,6,26,.34)');
		g.fillStyle = l; g.beginPath(); g.arc(P.mid[0], P.mid[1], P.rim, 0, 2 * Math.PI); g.fill();
		l = g.createRadialGradient(P.mid[0], P.mid[1], P.rim * .93, P.mid[0], P.mid[1], P.rim * 1.09);
		l.addColorStop(0, 'rgba(' + edge + ',0)'); l.addColorStop(.43, 'rgba(' + edge + ',.5)'); l.addColorStop(.46, 'rgba(' + edge + ',.34)'); l.addColorStop(1, 'rgba(' + edge + ',0)');
		g.fillStyle = l; g.beginPath(); g.arc(P.mid[0], P.mid[1], P.rim * 1.1, 0, 2 * Math.PI); g.fill();
	};
}
/* The backdrops are alive. Each picture is painted once; then, 30 times a second, the graphics
   chip draws it with its gas on the move: every point shows the picture from a little upstream -
   twice, half a round apart, the one fading in while the other fades out, so that it flows on
   and on and never tears. A coarse grid (GRID: u = the place in the picture) works out where
   the gas goes (S, for the one and the other), which round it is (L.x), and the light on it */
var LIVE_FLOW = SKY_NOISE.slice(0, SKY_NOISE.indexOf('float fbm(')) +
	'vec2 curl(vec2 q){const float e=.07;return vec2(n(q+vec2(0,e))-n(q-vec2(0,e)),n(q-vec2(e,0))-n(q+vec2(e,0)))/(2.*e);}' +
	/* (other swirls in every round k: it is never the same twice) */
	'vec2 swirl(vec2 p,float k){return curl(p*2.2+vec2(3.1,1.7)*k)*.50+curl(p*4.9+vec2(-2.3,4.1)*k+9.)*.20;}' +
	'uniform float t,A;uniform vec2 grid;uniform vec4 at;out vec2 u;out vec4 S,L;';
var LIVE_GRID = 'vec2 g=vec2(float(gl_VertexID>>1),float(gl_InstanceID+(gl_VertexID&1)))/grid;gl_Position=vec4(g*2.-1.,0,1);u=at.xy+g*at.zw;vec2 p=(u-.5)*vec2(A,1.);';
/* (never burnt out: the brightest keep their colour; and a grain finer than the screen's colours: no steps in the dark) */
var LIVE_END = 'float m=max(x.r,max(x.g,x.b));if(m>.78)x*=(.78+.22*(1.-exp((.78-m)*3.4)))/m;' +
	'o=vec4(x+(fract(sin(dot(gl_FragCoord.xy,vec2(12.9898,78.233)))*43758.5453)-.5)/255.,1.);}';
/* The nebula: a whirl round its bright heart (H), a stream along its band. Light that wanders
   over the clouds (L.y) and runs along the strands (L.z), clouds that flare up (L.w), the heart's
   beat (G). Its arrangement slowly shifts as well, all but the heart */
var LIVE_GAS = LIVE_FLOW + 'out float G;const vec2 H=vec2(.1925,-.0867);' +
	'void main(){' + LIVE_GRID + 'vec2 v=p-H,f;float l=dot(v,v);' +
	'f=vec2(-v.y,v.x)*exp(-l*6.5)*3.1+vec2(.24,.10);L.x=t/7.5+n(p*1.7+5.)*.9;' +
	'S=vec4(f+swirl(p,floor(L.x)),f+swirl(p,floor(L.x+.5)+.5))*.145/vec4(A,1.,A,1.);' +
	'u+=(vec2(n(p*1.5+vec2(t*.031,2.)),n(p*1.5+vec2(7.,t*.027)))-.5)*vec2(.085,.13)*(1.-exp(-l*14.));' +
	'L.y=mix(.42+.60*n(p*2.9+vec2(t*.11,-t*.06))+.42*n(p*6.1-vec2(t*.17,t*.09)+7.),1.08,exp(-l*20.));' +
	'L.z=dot(p,vec2(15.,6.))+4.5*n(p*3.7+2.)-t*1.5;L.w=0.;' +
	'for(int i=0;i<3;i++){float k=float(i),q=t/5.+k*.37,j=floor(q),e=fract(q)*5.;vec2 z=(vec2(h(vec2(j+.31,k*3.7+1.3)),h(vec2(j+.77,k*5.3+2.9)))-.5)*vec2(A*.62,.86),d=p-z;' +
	'L.w+=smoothstep(0.,.16,e)*exp(-e*2.1)*step(.25,h(vec2(j+.13,k*7.1+4.7)))*exp(-dot(d,d)*30.);}' +
	'G=exp(-l*30.)*(.12+.09*sin(t*.9)+.04*sin(t*2.3+1.));}';
var LIVE_LIGHT = 'uniform sampler2D s;in vec2 u;in vec4 S,L;in float G;out vec4 o;' +
	'void main(){float a=fract(L.x),b=fract(L.x+.5);vec4 c=mix(texture(s,u-S.xy*(a-.5)),texture(s,u-S.zw*(b-.5)),abs(1.-2.*a));' +
	'vec3 x=c.rgb*L.y+c.a*pow(.5+.5*sin(L.z),5.)*vec3(.30,.55,1.)*.62+(c.rgb*2.6+vec3(.008,.016,.05))*L.w+vec3(.28,.55,1.)*G;' + LIVE_END;
/* The galaxy: a disc seen at a slant (q: the place on it, 1 = its edge) in front of deep space.
   Its arms turn as a whole, once in two and a half minutes; its gas and its stars go round faster near the
   middle and slower far out (DISC_RATE, 1 = as the arms), and so through the arms. D: swirls
   in it; light runs outwards along the arms, and wanders over them (L.z); the heart beats */
var DISC_TURN = 2 * Math.PI / 150, DISC_RATE = '(.35+.42/(r+.12))';
var LIVE_DISC = LIVE_FLOW + 'uniform vec4 disc;out vec2 q;out vec4 D;' +
	'void main(){' + LIVE_GRID + 'vec2 d=(g-disc.xy)*disc.zw,f=vec2(.20,.08);q=vec2(d.x*.9613+d.y*.2756,(d.y*.9613-d.x*.2756)/.66);' +
	'L.x=t/9.+n(p*1.6+3.)*.9;float i=floor(L.x),j=floor(L.x+.5)+.5;S=vec4(f+swirl(p,i),f+swirl(p,j))*.11/vec4(A,1.,A,1.);' +
	'D=vec4(swirl(q*1.3+4.,i),swirl(q*1.3+4.,j))*.034;' +
	'L.y=.55+.95*n(p*2.6+vec2(t*.08,-t*.05));L.z=.48+.50*n(q*2.7+vec2(t*.13,t*.08))+.34*n(q*6.-vec2(t*.16,-t*.12)+5.);L.w=3.*n(q*3.1+1.);}';
var LIVE_TURN = 'uniform sampler2D s,s2;uniform float t,turn;in vec2 u,q;in vec4 S,D,L;out vec4 o;' +
	'vec4 arms(vec2 p,float r,float a){float e=turn+(' + DISC_RATE + '-1.)*' + (DISC_TURN * 9).toFixed(4) + '*(a-.5),c=cos(e),z=sin(e);return textureLod(s2,vec2(p.x*c-p.y*z,p.x*z+p.y*c)*.5+.5,0.);}' +
	'void main(){float a=fract(L.x),b=fract(L.x+.5),w=abs(1.-2.*a),r=length(q);' +
	'vec3 x=mix(textureLod(s,u-S.xy*(a-.5),0.).rgb,textureLod(s,u-S.zw*(b-.5),0.).rgb,w)*L.y;' +
	'if(r<1.05){vec4 c=mix(arms(q-D.xy*(a-.5),r,a),arms(q-D.zw*(b-.5),r,b),w);' +
	'c.rgb*=mix(L.z,1.12,exp(-r*r*40.))+pow(.5+.5*sin(log(r+.045)*8.5-t*1.15+L.w),4.)*smoothstep(.06,.22,r)*.62;x=x*(1.-c.a)+c.rgb;' +
	'x+=vec3(1.,.90,.98)*exp(-r*r*130.)*(.24+.12*sin(t*.9)+.05*sin(t*2.1))+vec3(.70,.40,1.)*exp(-r*8.)*(.10+.07*sin(t*.9));}' + LIVE_END;
/* The stars, each a small square: a = place (px from the top left), size, a number of its own;
   b = colour. Each twinkles for itself, the nearer (larger) ones drift by faster; those larger
   than 3 px have rays, which grow, shrink and sway */
var LIVE_STAR = 'layout(location=0) in vec4 a;layout(location=1) in vec4 b;uniform vec2 size;uniform float t,k;out vec2 q;out vec4 C;out float R;' +
	'void main(){vec2 u=vec2(float(gl_VertexID&1),float(gl_VertexID>>1))*2.-1.,p=a.xy;float s=a.z,w=fract(a.w*17.3),e,B,m,r;R=0.;' +
	'if(s>3.){R=1.;e=s*(.84+.16*sin(t*(.8+w)+a.w*40.));B=.82+.18*sin(t*(1.3+w)+a.w*60.);r=.08*sin(t*.4+a.w*30.);q=u;u=mat2(cos(r),sin(r),-sin(r),cos(r))*u;}' +
	'else{p=mod(p+vec2(.93,-.37)*t*(.5+2.2*s*s),size+24.)-12.;m=max(s,.75/k);B=s*s/(m*m)*(1.-(.28+.68*step(.72,w))*(.5+.5*sin(t*(1.2+3.2*w)+a.w*90.)));' +
	'e=s>1.12?5.*s:2.3*m;q=u*e/m;R=s>1.12?-1.:0.;}' +
	'C=vec4(b.rgb,b.a*B);gl_Position=vec4((p+u*e)/size*vec2(2.,-2.)+vec2(-1.,1.),0,1);}';
var LIVE_SHINE = 'in vec2 q;in vec4 C;in float R;out vec4 o;' +
	'void main(){float d=dot(q,q);vec3 c;if(R>.5){vec2 b=abs(q),y=max(vec2(0),1.-b),z=b.yx/(.017*y+.004),r=exp(-z*z)*pow(y,vec2(1.6));' +
	'c=vec3(exp(-d*650.))+mix(C.rgb,vec3(1),.6)*(r.x+r.y)*.95+C.rgb*(.5*exp(-d*95.)+.15*exp(-d*14.));}' +
	'else c=C.rgb*(exp(-d*1.2)+(R<-.5?.3*pow(max(0.,1.-sqrt(d)*.2),2.):0.));o=vec4(c*C.a,0);}';
/* The stars of the galaxy: a = how far from its middle, at which angle, size, own number. Each
   goes round at its own pace, brighter while it passes through an arm (s2: the arms' picture);
   those with rays flare up, somewhere else in the arms each time */
var LIVE_ORBIT = SKY_NOISE.slice(0, SKY_NOISE.indexOf('float n(')) +
	'layout(location=0) in vec4 a;layout(location=1) in vec4 b;uniform sampler2D s2;uniform vec2 size,mid;uniform float t,k,R0,turn;out vec2 q;out vec4 C;out float R;' +
	'void main(){vec2 u=vec2(float(gl_VertexID&1),float(gl_VertexID>>1))*2.-1.,p;float s=a.z,w=fract(a.w*17.3),r=a.x,e,B,m,o;' +
	'if(s>3.){float j=t/7.+a.w*23.,i=floor(j),f=fract(j)*7.;r=.16+.5*h(vec2(i+.3,a.w*71.));o=log(r+.045)*3.3-.65+3.1416*step(.5,h(vec2(i+.7,a.w*53.)))+.3*(h(vec2(i+.1,a.w*37.))-.5)-turn;' +
	'B=smoothstep(0.,.18,f)*exp(-f*.95);e=s*(.55+.45*B);R=1.;q=u;}' +
	'else{o=a.y-t*' + DISC_TURN.toFixed(5) + '*' + DISC_RATE + ';float c=cos(turn),z=sin(turn);p=r*vec2(cos(o),sin(o));vec3 l=textureLod(s2,vec2(p.x*c-p.y*z,p.x*z+p.y*c)*.5+.5,0.).rgb;' +
	'm=max(s,.75/k);B=s*s/(m*m)*(.16+1.5*max(l.r,max(l.g,l.b)))*smoothstep(1.,.75,r)*(1.-(.25+.6*step(.75,w))*(.5+.5*sin(t*(1.2+3.2*w)+a.w*90.)));e=s>1.12?5.*s:2.3*m;q=u*e/m;R=s>1.12?-1.:0.;}' +
	'p=r*vec2(cos(o),sin(o)*.66);p=mid+R0*vec2(p.x*.9613-p.y*.2756,-(p.x*.2756+p.y*.9613));' +
	'C=vec4(b.rgb,b.a*B);gl_Position=vec4((p+u*e)/size*vec2(2.,-2.)+vec2(-1.,1.),0,1);}';
/* (sky: SKY_PARTS) */
function livePaint(sky) {
	var made = null, at = null, failed = false, later;
	/* a program, and where its settings are */
	function program(gl, vertex, fragment, names) { return { pr: glProgram(gl, vertex, fragment), names: names }; }
	function ready(gl, p) { var u = {}; glReady(gl, p.pr); p.names.split(' ').forEach(function(n) { u[n] = gl.getUniformLocation(p.pr, n); }); p.u = u; }
	/* the programs, made ready beside the page's other work: that can take the browser a second */
	function make(gl) {
		made = { ready: false, sky: sky.pictures.map(function(p) {
				return program(gl, 'void main(){vec2 p=vec2((gl_VertexID<<1)&2,gl_VertexID&2);gl_Position=vec4(p*2.-1.,0,1);}',
					'uniform vec2 size;out vec4 o;' + SKY_NOISE + 'void main(){vec2 uv=gl_FragCoord.xy/size;' + p[2] + '}', 'size');
			}), gas: program(gl, sky.gas, sky.light, 't A grid at disc turn s s2'), star: program(gl, LIVE_STAR, LIVE_SHINE, 't k size'),
			orbit: sky.orbits && program(gl, LIVE_ORBIT, LIVE_SHINE, 't k size mid R0 turn s2') };
		made.all = made.sky.concat(made.gas, made.star, made.orbit || []);
		later = gl.getExtension('KHR_parallel_shader_compile');
	}
	/* the pictures, as textures (without a graphics chip it takes long: smaller ones) */
	function pictures(gl) {
		var few = softwareGl(gl.canvas) ? .4 : Math.min(1, Math.max(window.innerWidth || 0, 900) / 1900), f = gl.createFramebuffer();
		sky.pictures.forEach(function(p, i) {
			var w = Math.round(p[0] * few), h = Math.round(p[1] * few), x = gl.createTexture();
			ready(gl, made.sky[i]); gl.uniform2f(made.sky[i].u.size, w, h);
			gl.activeTexture(gl.TEXTURE0 + i); gl.bindTexture(gl.TEXTURE_2D, x);
			gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, null);
			[ [ gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE ], [ gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE ], [ gl.TEXTURE_MIN_FILTER, gl.LINEAR ], [ gl.TEXTURE_MAG_FILTER, gl.LINEAR ] ].forEach(function(q) { gl.texParameteri(gl.TEXTURE_2D, q[0], q[1]); });
			gl.bindFramebuffer(gl.FRAMEBUFFER, f); gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, x, 0);
			gl.viewport(0, 0, w, h); gl.drawArrays(gl.TRIANGLES, 0, 3);
			gl.bindFramebuffer(gl.FRAMEBUFFER, null); gl.deleteProgram(made.sky[i].pr);
		});
		gl.deleteFramebuffer(f);
		[ made.gas, made.star, made.orbit ].forEach(function(p) { if (p) ready(gl, p); });
		made.none = gl.createVertexArray(); made.ready = true;
	}
	/* stars, eight numbers each, ready to be drawn */
	function keep(gl, was, v) {
		var b = was || { a: gl.createVertexArray(), b: gl.createBuffer() };
		gl.bindVertexArray(b.a); gl.bindBuffer(gl.ARRAY_BUFFER, b.b);
		if (!was)
			[ 0, 1 ].forEach(function(k) { gl.enableVertexAttribArray(k); gl.vertexAttribPointer(k, 4, gl.FLOAT, false, 32, 16 * k); gl.vertexAttribDivisor(k, 1); });
		gl.bufferData(gl.ARRAY_BUFFER, new Float32Array(v), gl.STATIC_DRAW); b.n = v.length / 8;
		return b;
	}
	/* where they are: strewn over the map, and the bright ones where the picture has them; those of the galaxy: most near its middle */
	function strew(gl) {
		var r = seeded(sky.stars[1]), v = [], n = sky.stars[0] * at.w * at.h / 1e6, i, x, y, z, s, c;
		for (i = 0; i < n; i++) {
			x = r() * (at.w + 24); y = r() * (at.h + 24); z = r(); s = .45 + .95 * Math.pow(r(), 5) + (z > .985 ? .5 : 0);
			c = z > .93 ? [ 1, .73, .54 ] : z > .72 ? [ .62, .75, 1 ] : z > .6 ? [ 1, .78, .94 ] : [ .95, .96, 1 ];
			v.push(x, y, s, r(), c[0], c[1], c[2], .3 + .7 * Math.pow(r(), 1.4));
		}
		sky.stars[2].forEach(function(b) {
			c = b[3].split(',');
			v.push(at.X + b[0] * at.U, at.Y + b[1] * at.U, 58 * b[2] * at.U / 1542, r(), c[0] / 255, c[1] / 255, c[2] / 255, 1);
		});
		made.stars = keep(gl, made.stars, v);
		if (sky.orbits) {
			v = []; n = sky.orbits * Math.min(1, at.U / 1400);
			while (v.length < 8 * n) {
				x = .03 + .95 * r();
				if (r() > 3.1 * x * Math.exp(1 - 3.1 * x)) continue;
				z = r(); s = .45 + .85 * Math.pow(r(), 4) + (z > .985 ? .45 : 0);
				c = z > .9 ? [ 1, .62, .95 ] : z > .45 + x * .3 ? [ .80, .72, 1 ] : x > .3 ? [ .60, .76, 1 ] : [ 1, .92, 1 ];
				v.push(x, r() * 2 * Math.PI, s, r(), c[0], c[1], c[2], .35 + .65 * r());
			}
			for (i = 0; i < 9; i++) v.push(0, 0, (34 + 26 * r()) * Math.max(.45, at.U / 1542), r(), i % 3 ? .78 : 1, .78, i % 3 ? 1 : .95, 1);
			made.orbits = keep(gl, made.orbits, v);
		}
		at.strewn = true;
	}
	function paint(gl, t, w, h) {
		var p, turn;
		if (failed || !at) return;
		if (gl.isContextLost()) { made = null; return; }
		try {
			if (!made) { make(gl); at.strewn = false; }
			if (!made.ready) {
				if (later && !made.all.every(function(p) { return gl.getProgramParameter(p.pr, later.COMPLETION_STATUS_KHR); })) return;
				pictures(gl);
			}
			if (!at.strewn) strew(gl);
		}
		/* (none: the backdrop stays the sea's plain colour) */
		catch (e) { failed = true; noteError('sky', e && (e.message || e)); return; }
		t %= 36000; turn = (t * DISC_TURN) % (2 * Math.PI);
		gl.viewport(0, 0, gl.drawingBufferWidth, gl.drawingBufferHeight);
		p = made.gas; gl.disable(gl.BLEND); gl.useProgram(p.pr); gl.bindVertexArray(made.none);
		gl.uniform1f(p.u.t, t); gl.uniform1f(p.u.A, sky.pictures[0][0] / sky.pictures[0][1]); gl.uniform2f(p.u.grid, 96, 54); gl.uniform1i(p.u.s, 0);
		/* (the whole of it sways a little too) */
		gl.uniform4f(p.u.at, -at.left / at.wide + .010 * Math.sin(t * .05), 1 - (h - at.top) / at.high + .008 * Math.cos(t * .041), w / at.wide, h / at.high);
		if (sky.orbits) { gl.uniform4f(p.u.disc, at.mid[0] / w, 1 - at.mid[1] / h, w / at.R, h / at.R); gl.uniform1f(p.u.turn, turn); gl.uniform1i(p.u.s2, 1); }
		gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 194, 54);
		gl.enable(gl.BLEND); gl.blendFunc(gl.ONE, gl.ONE);
		[ [ made.star, made.stars ], [ made.orbit, made.orbits ] ].forEach(function(x) {
			p = x[0];
			if (!p) return;
			gl.useProgram(p.pr); gl.bindVertexArray(x[1].a);
			gl.uniform1f(p.u.t, t); gl.uniform1f(p.u.k, gl.drawingBufferWidth / w); gl.uniform2f(p.u.size, w, h);
			if (p === made.orbit) { gl.uniform2f(p.u.mid, at.mid[0], at.mid[1]); gl.uniform1f(p.u.R0, at.R); gl.uniform1f(p.u.turn, turn); gl.uniform1i(p.u.s2, 1); }
			gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, x[1].n);
		});
		gl.canvas.style.opacity = '';
	}
	paint.gl = paint.fixed = true;
	paint.now = function() { return !at ? '' : made && made.ready || failed ? [ at.w, at.h, at.X, at.Y, at.U ].join() : String(window.performance.now()); };
	/* laid out from the middle of the world (X, Y; U: its width, or more where the picture has to cover a tall map) */
	paint.lay = function(w, h, X, Y, W) {
		var ratio = sky.pictures[0][1] / sky.pictures[0][0], wide = Math.max(2.3 * W, 2.14 * Math.max(X, w - X), 2.18 * Math.max(Y, h - Y) / ratio);
		at = { w: w, h: h, X: X, Y: Y, U: wide / 2.3, wide: wide, high: wide * ratio, left: X - wide / 2, top: Y - wide * ratio / 2, strewn: false };
		if (sky.disc) { at.mid = [ X + sky.disc[0] * W, Y + sky.disc[1] * W ]; at.R = sky.disc[2] * W; }
	};
	return paint;
}

/* What lies behind the map in the styles with a backdrop (t.back): the sea is see-through there
   (clearSea). The pictures are laid out from the middle of the world and as large as it, so
   that their brightest places are over open sea when all of the world is in view. For each:
   its pictures (pixels, program), what moves them, its stars (how many to a million points,
   which arrangement; the bright ones: place in world widths from the world's middle, size,
   colour), the colour of the globe's edge; of the galaxy its middle and radius, its stars */
var SKY_PARTS = {
	spiral: { pictures: [ [ 1920, 1010, SKY_DEEP ], [ 2000, 2000, SKY_SPIRAL ] ], gas: LIVE_DISC, light: LIVE_TURN, disc: [ -.0895, .0214, .765 ], orbits: 5200,
		stars: [ 1500, 11, [ [ -.535, .26, 1, '205,190,255' ], [ .53, -.25, .9, '190,205,255' ], [ .43, .27, .75, '255,200,240' ], [ -.36, .20, .8, '190,200,255' ], [ -.55, -.21, .7, '255,205,235' ] ] ], edge: '130,140,255' },
	nebula: { pictures: [ [ 2400, 1263, SKY_DREAM ] ], gas: LIVE_GAS, light: LIVE_LIGHT,
		stars: [ 2300, 57, [ [ .2335, .1055, 1.4, '170,215,255' ], [ -.577, -.193, 1.15, '170,200,255' ], [ -.285, .108, .8, '255,190,240' ], [ -.078, .125, .65, '190,205,255' ],
			[ .558, -.154, 1, '255,205,170' ], [ .6, .29, .85, '180,205,255' ], [ .136, .245, .7, '205,190,255' ], [ -.545, .30, .9, '255,180,215' ] ] ], edge: '110,170,255' }
};
function skyBack(kind, view) {
	var sky = SKY_PARTS[kind], live, field, timer, watch, was = '';
	view.layBack = null;
	if (!sky)
		return [];
	live = livePaint(sky);
	/* (as fine as the screen, 4 million points at the most) */
	field = mapCanvas(view, function(w, h) { return Math.min(fineScale(), Math.sqrt(4e6 / (w * h))) * (view.slowGl ? .5 : 1); }, 30, live);
	field.classList.add('lf-bk-live'); field.style.opacity = '0';
	function lay() {
		var b = field.parentNode, w = b ? b.clientWidth : 0, h = b ? b.clientHeight : 0, X, W;
		if (!b) { if (watch) watch.disconnect(); return; }
		if (!(w > 0 && h > 0)) return;
		/* (the middle of what the side panel leaves of the map) */
		X = (w - view.panelPad()) / 2;
		W = 512 * Math.pow(2, view.fitZoom());
		if (was === [ w, h, X, W ].join()) return;
		was = [ w, h, X, W ].join();
		live.lay(w, h, X, W <= h ? h - .553 * W : h / 2, W);   /* (a map taller than the world: the world at its bottom, constrainView) */
	}
	/* (laid out again when the panel is folded away or shown, for another Map size, and in a window of another size) */
	view.layBack = lay;
	window.requestAnimationFrame(function() {
		lay();
		if (window.ResizeObserver && field.parentNode) {
			watch = new window.ResizeObserver(function() { window.clearTimeout(timer); timer = window.setTimeout(lay, 120); });
			watch.observe(field.parentNode);
		}
	});
	return [ field, mapCanvas(view, 1, 0, glassBall(sky.edge)) ];
}

/* decoration drawn over the map in the styles that have some (never catches clicks) */
function themeFx(kind, view) {
	var r, nodes = [], i, d;
	function shooting(n, seed) {
		r = seeded(seed);
		for (i = 0; i < n; i++)
			nodes.push(E('div', { 'class': 'lf-shoot', 'style': 'top:' + (5 + r() * 45).toFixed(0) + '%;left:' + (20 + r() * 75).toFixed(0) + '%;' +
				'animation-duration:' + (d = (6 + r() * 6).toFixed(1)) + 's;animation-timing-function:steps(' + Math.round(d * 20) + ');' +
				'animation-delay:' + (i * 2.7 + r() * 2).toFixed(1) + 's' }));
	}
	if (kind === 'galaxy') {
		nodes.push(E('div', { 'class': 'lf-fx-nebula' }));
		nodes.push(E('div', { 'class': 'lf-fx-nebula lf-fx-nebula2' }));
		nodes.push(E('div', { 'class': 'lf-fx-stars lf-fx-far', 'style': 'background-image:' + starTile(160, 7) }));
		nodes.push(E('div', { 'class': 'lf-fx-stars lf-fx-near', 'style': 'background-image:' + starTile(40, 99) + ';background-size:384px 384px' }));
		shooting(4, 21);
	}
	else if (kind === 'nebula' || kind === 'spiral')
		shooting(7, 35);
	else if (kind === 'antarctica') {
		nodes.push(E('div', { 'class': 'lf-fx-stars lf-fx-far', 'style': 'background-image:' + starTile(60, 31) }));
		/* (soft light: a coarse canvas, stretched) */
		nodes.push(mapCanvas(view, .5, 24, auroraPaint(.75, 1)));
		nodes.push(mapCanvas(view, fineScale(), 20, polarPaint()));
		nodes.push(E('div', { 'class': 'lf-fx-an-wind' }, [ E('div', { 'class': 'lf-fx-an-snow', 'style': 'background-image:' + snowTile(46, 13, 1.1) }) ]));
	}
	else if (kind === 'cyberpunk') {
		nodes.push(E('div', { 'class': 'lf-fx-cy-skyline', 'style': 'background-image:' + skylineSvg(0) }));
		/* the windows in 6 groups, each switching its lights on and off on a clock of its own: they look random */
		for (i = 1; i <= 6; i++)
			nodes.push(E('div', { 'class': 'lf-fx-cy-skyline lf-fx-cy-win lf-fx-cy-win' + i, 'style': 'background-image:' + skylineSvg(i) }));
		nodes.push(E('div', { 'class': 'lf-fx-cy-horizon' }));
		nodes.push(E('div', { 'class': 'lf-fx-cy-floor' }, [ E('div', { 'class': 'lf-fx-cy-grid' }) ]));
		nodes.push(E('div', { 'class': 'lf-fx-cy-rain lf-fx-cy-rain1', 'style': 'background-image:' + rainTile(60, 5, '#00f0ff') }));
		nodes.push(E('div', { 'class': 'lf-fx-cy-rain lf-fx-cy-rain2', 'style': 'background-image:' + rainTile(26, 17, '#ff2bd6') + ';background-size:384px 384px' }));
		nodes.push(E('div', { 'class': 'lf-fx-cy-lines' }));
		nodes.push(E('div', { 'class': 'lf-fx-cy-sweep' }));
		nodes.push(E('div', { 'class': 'lf-fx-cy-glitch' }, [ E('i'), E('i'), E('i') ]));
		nodes.push(E('div', { 'class': 'lf-fx-cy-frame' }));
		[ 'tl', 'tr', 'bl', 'br' ].forEach(function(c) { nodes.push(E('div', { 'class': 'lf-fx-cy-c lf-fx-cy-' + c })); });
		nodes.push(E('div', { 'class': 'lf-fx-cy-hud' }, [ 'LF://NET ', E('b', {}, '\u25c6'), ' GRID ONLINE', E('span', { 'class': 'lf-fx-cursor lf-fx-cy-cursor' }) ]));
	}
	else if (kind === 'winter') {
		nodes.push(E('div', { 'class': 'lf-fx-frost' }));
		/* (each snow layer falls in a wrapper that sways it sideways: both moved, never redrawn) */
		nodes.push(E('div', { 'class': 'lf-fx-sway lf-fx-sway1' }, [ E('div', { 'class': 'lf-fx-snow lf-fx-snow1', 'style': 'background-image:' + snowTile(90, 3, 1.4) }) ]));
		nodes.push(E('div', { 'class': 'lf-fx-sway lf-fx-sway2' }, [ E('div', { 'class': 'lf-fx-snow lf-fx-snow2', 'style': 'background-image:' + snowTile(40, 11, 2.6) + ';background-size:384px 384px' }) ]));
		nodes.push(E('div', { 'class': 'lf-fx-lights lf-fx-lights1', 'style': 'background-image:' + lightsStrip(0) }));
		nodes.push(E('div', { 'class': 'lf-fx-lights lf-fx-lights2', 'style': 'background-image:' + lightsStrip(1) }));
	}
	else if (kind === 'terminal') {
		nodes.push(E('div', { 'class': 'lf-fx-crt' }));
		nodes.push(E('div', { 'class': 'lf-fx-refresh' }));
		nodes.push(E('div', { 'class': 'lf-fx-prompt' }, [ 'root@router:~# lobbyfence watch', E('span', { 'class': 'lf-fx-cursor' }) ]));
		nodes.push(E('div', { 'class': 'lf-fx-tube' }));
	}
	else if (kind === 'storm') {
		nodes.push(E('div', { 'class': 'lf-fx-st-clouds lf-fx-st-c1', 'style': 'background-image:' + cloudTile(3) }));
		nodes.push(E('div', { 'class': 'lf-fx-st-clouds lf-fx-st-c2', 'style': 'background-image:' + cloudTile(8) }));
		nodes.push(E('div', { 'class': 'lf-fx-st-slant' }, [ E('div', { 'class': 'lf-fx-st-rain', 'style': 'background-image:' + stormRain(110, 6) }) ]));
		nodes.push(E('div', { 'class': 'lf-fx-st-flash' }));
		nodes.push(E('div', { 'class': 'lf-fx-st-bolt', 'style': 'background-image:' + boltSvg() }));
		nodes.push(E('div', { 'class': 'lf-fx-st-dark' }));
	}
	else if (kind === 'arcade') {
		nodes.push(E('div', { 'class': 'lf-fx-ar-stars', 'style': 'background-image:' + pixelStars(70, 5) }));
		nodes.push(E('div', { 'class': 'lf-fx-ar-stars lf-fx-ar-blink', 'style': 'background-image:' + pixelStars(40, 23) }));
		nodes.push(E('div', { 'class': 'lf-fx-ar-pixels' }));
		nodes = nodes.concat(arcadeGame(view));
		nodes.push(E('div', { 'class': 'lf-fx-ar-crt' }));
	}
	else if (kind === 'pirate') {
		nodes.push(E('div', { 'class': 'lf-fx-paper', 'style': 'background-image:' + paperTile() }));
		nodes.push(E('div', { 'class': 'lf-fx-rhumb', 'style': 'background-image:' + rhumbLines() }));
		nodes.push(E('div', { 'class': 'lf-fx-compass', 'style': 'background-image:' + compassRose() }));
		nodes.push(E('div', { 'class': 'lf-fx-vignette' }));
	}
	return nodes;
}

function svgUrl(svg) {
	return 'url("data:image/svg+xml,' + encodeURIComponent(svg) + '")';
}

/* the skyline on the horizon: the towers (0), or one of 6 groups of their lit
   windows (1-6: a layer each, switched on and off on its own) - the same
   towers and windows every time */
function skylineSvg(lit) {
	/* (the towers from one sequence of random numbers, every tower's windows from
	   one of their own: the windows sit on the same towers in every layer) */
	var r = seeded(77), x = 0, n = 0, o = '<svg xmlns="http://www.w3.org/2000/svg" width="1200" height="120" viewBox="0 0 1200 120">';
	while (x < 1200) {
		var w = 18 + r() * 42, h = 26 + r() * 86, y = 120 - h, c = r() > .6 ? '#ff2bd6' : '#00f0ff', rim = r() > .55, ant = r() > .8, gap = 2 + r() * 6, q = seeded(1000 + 31 * n++);
		if (!lit) {
			o += '<rect x="' + x.toFixed(0) + '" y="' + y.toFixed(0) + '" width="' + w.toFixed(0) + '" height="' + h.toFixed(0) + '" fill="#0b0618"/>';
			if (rim) o += '<rect x="' + x.toFixed(0) + '" y="' + y.toFixed(0) + '" width="' + w.toFixed(0) + '" height="1.5" fill="' + c + '" opacity=".8"/>';
			if (ant) o += '<rect x="' + (x + w / 2 - .75).toFixed(1) + '" y="' + (y - 10).toFixed(0) + '" width="1.5" height="10" fill="' + c + '"/>';
		}
		else {
			for (var wy = y + 5; wy < 116; wy += 7)
				for (var wx = x + 3; wx < x + w - 4; wx += 6) {
					var on = q() > .8, col = q() > .5 ? '#ffb000' : c, grp = 1 + Math.floor(q() * 6);
					if (on && grp === lit)
						o += '<rect x="' + wx.toFixed(0) + '" y="' + wy.toFixed(0) + '" width="2.5" height="2.5" fill="' + col + '"/>';
				}
		}
		x += w + gap;
	}
	return svgUrl(o + '</svg>');
}

/* a tile of neon rain: n thin streaks of one colour */
function rainTile(n, seed, col) {
	var r = seeded(seed), out = '<svg xmlns="http://www.w3.org/2000/svg" width="512" height="512">';
	for (var i = 0; i < n; i++)
		out += '<rect x="' + (r() * 512).toFixed(1) + '" y="' + (r() * 512).toFixed(1) + '" width="1.2" height="' + (8 + r() * 34).toFixed(1) +
			'" rx=".6" fill="' + col + '" opacity="' + (0.25 + r() * 0.55).toFixed(2) + '"/>';
	return svgUrl(out + '</svg>');
}

/* soft storm clouds, one tile (repeats sideways as they drift) */
function cloudTile(seed) {
	var r = seeded(seed), o = '<svg xmlns="http://www.w3.org/2000/svg" width="1200" height="800"><defs><filter id="b"><feGaussianBlur stdDeviation="38"/></filter></defs><g filter="url(#b)">';
	/* (each cloud drawn again a tile to the left and right: no seam where the tile repeats) */
	for (var i = 0; i < 14; i++) {
		var cx = r() * 1200, cy = 140 + r() * 520, rx = (120 + r() * 200).toFixed(0), ry = (50 + r() * 70).toFixed(0), f = r() > .5 ? '#3a4656' : '#2a3442', op = (0.35 + r() * 0.35).toFixed(2);
		[ -1200, 0, 1200 ].forEach(function(d) {
			o += '<ellipse cx="' + (cx + d).toFixed(0) + '" cy="' + cy.toFixed(0) + '" rx="' + rx + '" ry="' + ry + '" fill="' + f + '" opacity="' + op + '"/>';
		});
	}
	return svgUrl(o + '</g></svg>');
}

/* rain for the storm: longer, paler streaks */
function stormRain(n, seed) {
	var r = seeded(seed), o = '<svg xmlns="http://www.w3.org/2000/svg" width="512" height="512">';
	for (var i = 0; i < n; i++)
		o += '<rect x="' + (r() * 512).toFixed(1) + '" y="' + (r() * 512).toFixed(1) + '" width="1" height="' + (14 + r() * 30).toFixed(1) + '" fill="#c9d6e3" opacity="' + (0.18 + r() * 0.4).toFixed(2) + '"/>';
	return svgUrl(o + '</svg>');
}

/* a lightning bolt */
function boltSvg() {
	return svgUrl('<svg xmlns="http://www.w3.org/2000/svg" width="120" height="300" viewBox="0 0 120 300"><path d="M70 0 L40 110 L66 112 L28 220 L52 222 L20 300 L92 180 L64 178 L104 70 L76 68 L98 0 Z" ' +
		'fill="#f4f8ff" opacity=".9"/><path d="M70 0 L40 110 L66 112 L28 220 L52 222 L20 300" fill="none" stroke="#bcd8ff" stroke-width="10" opacity=".25"/></svg>');
}

/* pixel stars: 2-4 px squares in arcade colours */
function pixelStars(n, seed) {
	var r = seeded(seed), cols = [ '#ffffff', '#ffd400', '#00e5ff', '#ff2d55', '#39ff14' ], o = '<svg xmlns="http://www.w3.org/2000/svg" width="512" height="512" shape-rendering="crispEdges">';
	for (var i = 0; i < n; i++) {
		var s = r() > .85 ? 4 : 2;
		o += '<rect x="' + Math.floor(r() * 128) * 4 + '" y="' + Math.floor(r() * 128) * 4 + '" width="' + s + '" height="' + s + '" fill="' + cols[Math.floor(r() * cols.length)] + '" opacity="' + (0.5 + r() * 0.5).toFixed(2) + '"/>';
	}
	return svgUrl(o + '</svg>');
}

/* a pixel sprite from rows of characters: each character a 4 px square of its colour ('.' empty) */
function pixelSprite(rows, cols) {
	var o = '', w = rows[0].length * 4, h = rows.length * 4;
	rows.forEach(function(row, y) {
		for (var x = 0; x < row.length; x++)
			if (cols[row[x]]) o += '<rect x="' + x * 4 + '" y="' + y * 4 + '" width="4" height="4" fill="' + cols[row[x]] + '"/>';
	});
	return svgUrl('<svg xmlns="http://www.w3.org/2000/svg" width="' + w + '" height="' + h + '" shape-rendering="crispEdges">' + o + '</svg>');
}

/* the drone (LobbyFence's own, a quadcopter on a 13 x 9 grid) and its explosion */
function pixelDrone() {
	return pixelSprite([ '###.......###', '.#.........#.', '.##.#####.##.', '...#######...', '...##r#r##...', '...#######...', '.##.#####.##.', '.#.........#.', '###.......###' ],
		{ '#': '#00e5ff', 'r': '#ff2d55' });
}
function pixelBoom() {
	return pixelSprite([ '....y...y....', '.y...o.o...y.', '...o.ror.o...', '..o.rrwrr.o..', 'y.orrwwwrro.y', '...rwwwwwr...', 'y.orrwwwrro.y', '..o.rrwrr.o..', '...o.ror.o...', '.y...o.o...y.', '....y...y....' ],
		{ 'y': '#ffd400', 'o': '#ff8a00', 'r': '#ff2d55', 'w': '#ffffff' });
}

/* Retro arcade's mini game: a drone flies across the map - click it to shoot it
   down. Each hit scores more than the last (100, 200, 300 ...) and the higher
   the score, the faster the drones fly; the best score is kept in this browser. Only the drone
   catches clicks - everywhere else the map works as always. On the flat map it
   crosses from side to side; on the globe it orbits the world - in front of it,
   then out of sight behind it - on a tilted orbit of its own each time. */
function arcadeGame(view) {
	var score = 0, level = 0, hi = +store('arcade_hi') || 0, hud1, hudHi, hint, drone;
	function pad(n) { return ('000000' + n).slice(-6); }
	function height() { return (14 + Math.random() * 30).toFixed(0) + '%'; }
	function fly() {
		/* seconds a pass: 8, then 15% quicker with every hit - down to 1.2 (the 13th hit on); a step every twentieth */
		var d = Math.round(Math.max(1.2, 8 * Math.pow(0.85, level)) * 20) / 20;
		drone.style.top = height();
		drone.style.animation = 'none';
		void drone.offsetWidth;
		drone.style.animation = 'lf-ar-fly ' + d + 's steps(' + Math.round(d * 20) + ') infinite';
	}
	/* the orbit on the globe: tilt, where it crosses the equator, how far along;
	   the drone's place worked out 20 times a second from the globe's centre and
	   size on the screen (one degree there, measured, gives the globe's radius) */
	var orbit = { inc: 0, node: 0, t: 0, on: false, seen: false };
	function newOrbit() {
		orbit.inc = (20 + Math.random() * 50) * (Math.random() < .5 ? -1 : 1) * Math.PI / 180;
		orbit.node = Math.random() * 360;
		orbit.t = Math.random();
	}
	function orbitStep() {
		var map = view && view.map, still = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
		if (drone.isConnected) orbit.seen = true;
		else if (orbit.seen) { window.clearInterval(orbit.timer); return; }
		var globe = !!(view && view.globe && map && view.styleReady && typeof map.project === 'function' && typeof map.getCenter === 'function');
		var r = Math.PI / 180, c, pc, p2, R = 0, host = drone.parentNode;
		if (globe) {
			c = map.getCenter(); pc = map.project([ c.lng, c.lat ]); p2 = map.project([ c.lng, c.lat > 80 ? c.lat - 0.5 : c.lat + 0.5 ]);
			R = Math.sqrt(Math.pow(p2.x - pc.x, 2) + Math.pow(p2.y - pc.y, 2)) / (0.5 * r);
			/* zoomed in so far that the globe is bigger than the map: its orbit is off the
			   screen - the drone crosses from side to side as on the flat map */
			if (host && R > 0.8 * Math.max(host.clientWidth, host.clientHeight)) globe = false;
		}
		if (!globe) {
			if (orbit.on) { orbit.on = false; drone.classList.remove('lf-orbit', 'lf-behind'); drone.style.transform = ''; fly(); }
			return;
		}
		if (!orbit.on) { orbit.on = true; newOrbit(); drone.style.animation = 'none'; drone.classList.add('lf-orbit'); }
		if (document.hidden || drone.classList.contains('lf-hit'))
			return;
		/* a turn round the world: 16 s, then 15% quicker with every hit - down to 2.4 s */
		if (!still) orbit.t = (orbit.t + 0.05 / Math.max(2.4, 16 * Math.pow(0.85, level))) % 1;
		var A = 1.16;   /* (the orbit: 16% above the ground) */
		var th = 2 * Math.PI * orbit.t, x0 = Math.cos(th), y0 = Math.sin(th) * Math.cos(orbit.inc), z0 = Math.sin(th) * Math.sin(orbit.inc);
		var lon = (orbit.node + Math.atan2(y0, x0) / r - c.lng) * r, la = Math.asin(z0), cl = c.lat * r;
		var ex = Math.cos(la) * Math.sin(lon), ny = Math.sin(la) * Math.cos(cl) - Math.cos(la) * Math.sin(cl) * Math.cos(lon),
			vz = Math.sin(la) * Math.sin(cl) + Math.cos(la) * Math.cos(cl) * Math.cos(lon);
		/* behind the globe: out of sight (and out of reach) until it comes round again */
		drone.classList.toggle('lf-behind', vz < 0 && A * Math.sqrt(ex * ex + ny * ny) < 1);
		drone.style.transform = 'translate(' + (pc.x + R * A * ex - 32).toFixed(1) + 'px,' + (pc.y - R * A * ny - 24).toFixed(1) + 'px) scale(' + (0.85 + 0.3 * Math.max(0, vz)).toFixed(2) + ')';
	}
	hud1 = E('span', {}, '1UP  ' + pad(0));
	hudHi = E('span', { 'class': 'lf-fx-ar-hi' }, 'HI-SCORE  ' + pad(hi));
	hint = E('div', { 'class': 'lf-fx-ar-coin' }, 'SHOOT THE DRONE');
	drone = E('div', { 'class': 'lf-fx-ar-drone' }, [ E('div', { 'class': 'lf-fx-ar-bob', 'style': 'background-image:' + pixelDrone() }) ]);
	drone.addEventListener('animationiteration', function(ev) { if (ev.target === drone) drone.style.top = height(); });
	drone.addEventListener('pointerdown', function(ev) {
		var host = drone.parentNode, hr, r, at, gain;
		ev.preventDefault();
		ev.stopPropagation();
		if (!host || drone.classList.contains('lf-hit'))
			return;
		hr = host.getBoundingClientRect(); r = drone.getBoundingClientRect();
		at = 'left:' + (r.left - hr.left + r.width / 2).toFixed(0) + 'px;top:' + (r.top - hr.top + r.height / 2).toFixed(0) + 'px';
		level++;
		gain = 100 * level;
		score += gain;
		hud1.textContent = '1UP  ' + pad(score);
		if (score > hi) {
			hi = score;
			store('arcade_hi', hi);
			hudHi.textContent = 'HI-SCORE  ' + pad(hi);
		}
		hint.style.display = 'none';
		var boom = E('div', { 'class': 'lf-fx-ar-boom', 'style': at + ';background-image:' + pixelBoom() }), pts = E('div', { 'class': 'lf-fx-ar-pts', 'style': at }, '+' + gain);
		host.appendChild(boom);
		host.appendChild(pts);
		drone.classList.add('lf-hit');
		window.setTimeout(function() { boom.remove(); pts.remove(); }, 1000);
		window.setTimeout(function() { drone.classList.remove('lf-hit'); if (orbit.on) newOrbit(); else fly(); }, 1300);
	});
	drone.addEventListener('click', function(ev) { ev.stopPropagation(); });
	fly();
	orbit.timer = window.setInterval(function() { orbitStep(); }, 50);
	return [ drone, E('div', { 'class': 'lf-fx-ar-hud' }, [ hud1, hudHi ]), hint ];
}

/* a tile of snowflakes: n flakes up to `big` px across */
function snowTile(n, seed, big) {
	var r = seeded(seed), out = '<svg xmlns="http://www.w3.org/2000/svg" width="512" height="512">';
	for (var i = 0; i < n; i++)
		out += '<circle cx="' + (r() * 512).toFixed(1) + '" cy="' + (r() * 512).toFixed(1) + '" r="' + (0.6 + r() * big).toFixed(2) +
			'" fill="#ffffff" opacity="' + (0.35 + r() * 0.6).toFixed(2) + '"/>';
	return svgUrl(out + '</svg>');
}

/* a string of holiday lights hanging along the top: every other bulb lit
   (which ones: `odd`), the two strips take turns */
function lightsStrip(odd) {
	var cols = [ '#ff4d4d', '#ffd166', '#4ade80', '#60a5fa', '#f472b6' ], out = '<svg xmlns="http://www.w3.org/2000/svg" width="240" height="34">';
	out += '<path d="M0 6 Q30 22 60 6 T120 6 T180 6 T240 6" fill="none" stroke="#1b2a1f" stroke-width="1.6"/>';
	for (var i = 0; i < 8; i++) {
		var x = 15 + i * 30, y = 6 + (i % 2 ? 4 : 12), c = cols[(i * 3 + odd) % cols.length], on = (i % 2) === odd;
		out += '<rect x="' + (x - 2) + '" y="' + (y - 3) + '" width="4" height="4" fill="#2b3a30"/>' +
			(on ? '<circle cx="' + x + '" cy="' + (y + 6) + '" r="7" fill="' + c + '" opacity=".35"/>' : '') +
			'<ellipse cx="' + x + '" cy="' + (y + 6) + '" rx="3.2" ry="4.6" fill="' + c + '" opacity="' + (on ? 1 : 0.35) + '"/>';
	}
	return svgUrl(out + '</svg>');
}

/* paper grain for the old chart */
function paperTile() {
	return svgUrl('<svg xmlns="http://www.w3.org/2000/svg" width="256" height="256"><filter id="n"><feTurbulence type="fractalNoise" baseFrequency=".8" numOctaves="3" seed="7"/>' +
		'<feColorMatrix values="0 0 0 0 .36 0 0 0 0 .24 0 0 0 0 .1 0 0 0 .55 0"/></filter><rect width="256" height="256" filter="url(#n)"/></svg>');
}

/* the chart's rhumb lines: 32 lines out of the compass rose's centre */
function rhumbLines() {
	var out = '<svg xmlns="http://www.w3.org/2000/svg" width="3000" height="3000" viewBox="-1500 -1500 3000 3000"><g stroke="#6b4423" stroke-width="1">';
	for (var i = 0; i < 32; i++) {
		var a = i * Math.PI / 16;
		out += '<line x1="0" y1="0" x2="' + (1500 * Math.cos(a)).toFixed(1) + '" y2="' + (1500 * Math.sin(a)).toFixed(1) + '"' +
			(i % 4 ? ' stroke-dasharray="6 6" opacity=".6"' : '') + '/>';
	}
	return svgUrl(out + '</g></svg>');
}

/* a compass rose: 16 points, a ring with the degrees, N at the top */
function compassRose() {
	var o = '<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200" viewBox="-100 -100 200 200">', i, a;
	function pt(r, deg) { var t = (deg - 90) * Math.PI / 180; return (r * Math.cos(t)).toFixed(2) + ',' + (r * Math.sin(t)).toFixed(2); }
	function point(deg, len, w, c1, c2) {
		return '<polygon points="0,0 ' + pt(w, deg - 90) + ' ' + pt(len, deg) + '" fill="' + c1 + '"/>' +
			'<polygon points="0,0 ' + pt(w, deg + 90) + ' ' + pt(len, deg) + '" fill="' + c2 + '"/>';
	}
	o += '<circle r="74" fill="none" stroke="#5a3a1a" stroke-width="1.5"/><circle r="68" fill="none" stroke="#5a3a1a" stroke-width=".8"/>';
	for (i = 0; i < 72; i++) {
		a = i * 5;
		o += '<line x1="' + pt(68, a).split(',')[0] + '" y1="' + pt(68, a).split(',')[1] + '" x2="' + pt(i % 2 ? 71 : 74, a).split(',')[0] +
			'" y2="' + pt(i % 2 ? 71 : 74, a).split(',')[1] + '" stroke="#5a3a1a" stroke-width=".7"/>';
	}
	for (i = 0; i < 16; i++)
		if (i % 2) o += point(i * 22.5, 34, 5, '#c9a86b', '#8a6436');
	for (i = 0; i < 8; i += 2)
		o += point(i * 45 + 45, 46, 7, '#8a6436', '#e8d2a1');
	for (i = 0; i < 4; i++)
		o += point(i * 90, 64, 9, i ? '#5a3a1a' : '#9b3d1c', '#f2e3c0');
	o += '<circle r="5" fill="#f2e3c0" stroke="#5a3a1a" stroke-width="1.2"/>';
	[ [ 'N', 0 ], [ 'E', 90 ], [ 'S', 180 ], [ 'W', 270 ] ].forEach(function(l) {
		var c = pt(88, l[1]).split(',');
		o += '<text x="' + c[0] + '" y="' + c[1] + '" font-family="Georgia,serif" font-size="17" font-weight="bold" fill="' + (l[0] === 'N' ? '#9b3d1c' : '#5a3a1a') +
			'" text-anchor="middle" dominant-baseline="central">' + l[0] + '</text>';
	});
	return svgUrl(o + '</svg>');
}
var DEFAULT_THEME = 'midnight';
/* the home pin stays blue in every theme (the shapes take the theme's colour) */
function homeColor(t) { return t.dark ? '#3b82f6' : '#2563eb'; }

/* a colour k of the way from a to b (#rrggbb) */
function mixHex(a, b, k) {
	var x = parseInt(a.slice(1), 16), y = parseInt(b.slice(1), 16);
	return '#' + [ 16, 8, 0 ].map(function(sh) {
		var u = (x >> sh) & 255, v = (y >> sh) & 255;
		return ('0' + Math.round(u + (v - u) * k).toString(16)).slice(-2);
	}).join('');
}

/* Around the globe: space that sets it apart - its sea is the colour of the
   flat map's surroundings (--lf-sea), so the globe would melt into them. A dark
   style gets space a little lighter than its land, a light one space a good
   deal darker than its sea. */
function spaceColor(t) {
	var m = t.map;
	if (t.space)
		return t.space;
	return t.dark ? mixHex(m ? m.land : t.ui.panel, t.ui.text, 0.12) : mixHex((m && m.water) || t.sea || t.ui.panel, t.ui.text, 0.45);
}
/* how wide the page grows on a wide screen: the map about as wide as LuCI's
   column had it, and room for a wide side panel */
var WIDE_MAX = 1340;
/* a panel this wide (below the map on a narrower screen) shows its parts
   side by side */
var PANEL_TWO = 760;
var RIM_BAR = 64, RIM_OUT = 2;                           /* px: the bars that keep names off the map's edges (placeRim), so far outside them */
var LABEL_FADE = 300;                                    /* ms: map labels fading in and out (MapLibre's own default) */

var WORLD_BOUNDS = [ [ -180, -78 ], [ 180, 84 ] ];      /* the whole world - Greenland's north and Antarctica too */
/* Zoomed out as far as it goes (View > Map size), all of the world is in view
   - a map wider than the world is tall has empty sea at its sides then. Or the
   world fills the map from side to side ("Fill the width"). A wide map cannot
   show all of it then: Antarctica goes first (down to FIT_LANDS' south, just
   below Cape Horn), then the far north (down to its north), then a little of
   both. At least FIT_LEAST of it (in Mercator units: 69 degrees north to 51
   south) stays in view - on a map wider still, sea is left at the sides. */
var FIT_LANDS = [ -58, 75 ], FIT_LEAST = 2.7;

/* These administrative areas have no state point in the place tiles. Hawaii
 * and Puerto Rico have island names from zoom 8. Stop the extra labels there.
 * Label points from US Census TIGERweb (2020) and Geoscience Australia. */
var EXTRA_LABELS = { type: 'FeatureCollection', features: [
	{ type: 'Feature', properties: { name: 'Antarctica' }, geometry: { type: 'Point', coordinates: [ 100, -73 ] } },
	{ type: 'Feature', properties: { name: 'Hawaii', abbr: 'HI' }, geometry: { type: 'Point', coordinates: [ -155.495, 19.828 ] } },
	{ type: 'Feature', properties: { name: 'Puerto Rico', abbr: 'PR' }, geometry: { type: 'Point', coordinates: [ -66.411, 18.218 ] } },
	{ type: 'Feature', properties: { name: 'District of Columbia', abbr: 'DC' }, geometry: { type: 'Point', coordinates: [ -77.017, 38.904 ] } },
	{ type: 'Feature', properties: { name: 'Northern Territory', abbr: 'NT' }, geometry: { type: 'Point', coordinates: [ 133.358, -19.383 ] } },
	{ type: 'Feature', properties: { name: 'Australian Capital Territory', abbr: 'ACT' }, geometry: { type: 'Point', coordinates: [ 149.001, -35.49 ] } }
] };

/* The map's names in the page's language. The basemap (OpenMapTiles) has
 * names in many languages (name:de, name:ja ...): every name on the map shows
 * the page language's name where the map has one, else the one it showed
 * before. Countries (and Antarctica) are named by the browser instead
 * (Intl.DisplayNames, by their two-letter codes): it has them in every
 * language - Italian, Portuguese and Turkish too, which the map's own names
 * lack. An English page keeps the map's names as they are. */
var MAP_NAME_KEYS = {
	'zh-cn': [ 'name:zh-Hans', 'name:zh' ], 'zh-tw': [ 'name:zh-Hant', 'name:zh' ], 'pt-br': [ 'name:pt-BR', 'name:pt' ]
};
function mapLang() {
	var l = window.LFI18N && window.LFI18N.lang;
	return l && l !== 'en' ? l : null;
}
function mapLocale() {
	return mapLang() ? pageLocale() : null;
}

/* the browser's names for countries and regions, by code ({ DE: 'Deutschland', ... }) */
var regionNameCache = {};
function regionNames(loc) {
	var dn, out = {}, any = false, a, b, c, n;
	if (!loc)
		return null;
	if (Object.prototype.hasOwnProperty.call(regionNameCache, loc))
		return regionNameCache[loc];
	try {
		dn = new Intl.DisplayNames([ loc ], { type: 'region', fallback: 'none' });
	}
	catch (e) {
		dn = null;   /* (a browser without Intl.DisplayNames: the map's own names) */
	}
	for (a = 65; dn && a <= 90; a++)
		for (b = 65; b <= 90; b++) {
			c = String.fromCharCode(a, b);
			try { n = dn.of(c); } catch (e) { n = null; }
			if (n && n !== c) {
				out[c] = n;
				any = true;
			}
		}
	return (regionNameCache[loc] = any ? out : null);
}

/* an old-style text-field ("{name:latin}\n{name:nonlatin}") as an expression */
function tokenExpr(v) {
	var parts = [], re = /\{([^{}]+)\}/g, last = 0, m;
	while ((m = re.exec(v))) {
		if (m.index > last)
			parts.push(v.slice(last, m.index));
		parts.push([ 'to-string', [ 'get', m[1] ] ]);
		last = re.lastIndex;
	}
	if (last < v.length)
		parts.push(v.slice(last));
	return parts.length === 1 ? parts[0] : [ 'concat' ].concat(parts);
}

function localizeLabels(s) {
	var lang = mapLang(), keys, names, country = null;
	if (!lang)
		return s;
	keys = (MAP_NAME_KEYS[lang] || [ 'name:' + lang ]).map(function(k) { return [ 'get', k ]; });
	names = regionNames(mapLocale());
	if (names) {
		country = [ 'match', [ 'get', 'iso_a2' ] ];
		Object.keys(names).sort().forEach(function(c) { country.push(c, names[c]); });
	}
	(s.layers || []).forEach(function(l) {
		var tf = l.layout && l.layout['text-field'], places, wrap, i;
		if (l.type !== 'symbol' || tf == null || /^lf-/.test(String(l.id)) || !/name/.test(JSON.stringify(tf)))
			return;
		if (typeof tf === 'string')
			tf = tokenExpr(tf);
		else if (!Array.isArray(tf))
			return;   /* an old-style function: as it is */
		/* countries: the place layer's features with a country code */
		places = country && (l['source-layer'] === 'place' || /country/.test(String(l.id).toLowerCase()));
		wrap = function(t) {
			var ex = [ 'coalesce' ].concat(keys, [ t ]);
			return places ? country.concat([ ex ]) : ex;
		};
		/* ["zoom"] may only be the input of the outermost step: then each of
		   its texts gets the names; anywhere else the layer stays as it is */
		if (tf[0] === 'step' && JSON.stringify(tf[1]) === '["zoom"]' && JSON.stringify(tf.slice(2)).indexOf('["zoom"]') < 0) {
			tf = tf.slice();
			for (i = 2; i < tf.length; i += 2)
				tf[i] = wrap(tf[i]);
			l.layout['text-field'] = tf;
		}
		else if (JSON.stringify(tf).indexOf('["zoom"]') < 0)
			l.layout['text-field'] = wrap(tf);
	});
	return s;
}

/* The map's type has every script but Canadian syllabics (U+1400 to U+167F): the
   second line of names in northern Canada came out empty, or as what stands between
   the letters ("- - '" under Hudson Bay). Those names: their first line alone. */
function drawableNames(s) {
	var other = [ 'to-string', [ 'get', 'name:nonlatin' ] ];
	(s.layers || []).forEach(function(l) {
		var tf = l.type === 'symbol' && l.layout ? l.layout['text-field'] : null, text = JSON.stringify(tf || '');
		/* (["zoom"] may only be the input of the outermost step) */
		if (Array.isArray(tf) && text.indexOf('"name:nonlatin"') >= 0 && text.indexOf('["zoom"]') < 0)
			l.layout['text-field'] = [ 'case', [ 'all', [ 'has', 'name:latin' ], [ '>=', other, '\u1400' ], [ '<', other, '\u1680' ] ],
				[ 'get', 'name:latin' ], tf ];
	});
	return s;
}

/* The server dots: one layer for a place with one dot, and three more for a
   place where dots of different kinds meet (allowed and blocked servers in one
   city): those sit side by side instead of on top of each other */
var SERVER_DOTS = [ 'lf-servers', 'lf-servers-s1', 'lf-servers-s2', 'lf-servers-s3' ];
/* how far beside a server's dot a finger's tap still means that server (pixels) */
var TAP_REACH = 18;
var SLOT_SHIFT = [ [ 0, 0 ], [ -10, 0 ], [ 10, 0 ], [ 0, -15 ] ];

/* the number's colour on a dot: near-black on a light dot, white on a dark one
   (the treasure map's deep green and red, the light map's) */
function inkOn(hex) {
	var c = [ 1, 3, 5 ].map(function(i) { var v = parseInt(hex.substr(i, 2), 16) / 255; return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); });
	return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2] > 0.179 ? '#05070a' : '#ffffff';   /* (whichever stands out more) */
}

/* Names close to the map's sides (180 degrees) are written towards its middle,
   not across the side: where the world ends at the panel or at the window's
   edge, the end of "OCEANIA" was hidden (a user's pages - with more or less
   of it, depending on the window). Far zoomed out (zoom 0) from a little
   further in; at zoom 1 the next ones - "New Zealand" - just move over a bit
   (all the way, they would meet the Tasman Sea's name); from zoom 4 on there is
   room all round them. */
function edgeNames(s) {
	var none = [ 'literal', [ 0, 0 ] ];
	/* (the map data has Baffin Bay's name at the bay's north end, right where the
	   top edge of a wide map is with Fit: a little lower, amid the bay, it fits) */
	var baffin = [ '==', [ 'get', 'name_en' ], 'Baffin Bay' ];
	function band(w, e) {
		return [ 'within', { type: 'Polygon', coordinates: [ [ [ w, -85 ], [ e, -85 ], [ e, 85 ], [ w, 85 ], [ w, -85 ] ] ] } ];
	}
	function side(deg) {
		return [ 'case', band(180 - deg, 180), 'right', band(-180, deg - 180), 'left', 'center' ];
	}
	(s.layers || []).forEach(function(l) {
		var o = l.layout;
		if (l.type !== 'symbol' || !o || !o['text-field'] || o['text-anchor'] || o['text-variable-anchor'] || o['text-variable-anchor-offset'] || o['icon-image'] ||
		    (o['symbol-placement'] || 'point') !== 'point' || l.minzoom >= 4)
			return;
		o['text-anchor'] = [ 'step', [ 'zoom' ], side(12), 1, side(7), 4, 'center' ];
		if (!o['text-offset'])
			o['text-offset'] = [ 'step', [ 'zoom' ], none, 1, [ 'case', band(169, 173), [ 'literal', [ -0.7, 0 ] ], band(-173, -169), [ 'literal', [ 0.7, 0 ] ],
				baffin, [ 'literal', [ 0, 1.6 ] ], none ], 2, [ 'case', baffin, [ 'literal', [ 0, 2.8 ] ], none ], 4, none ];
	});
	return s;
}

/* Where a country's name may go while the world is small on the map (up to zoom 4): on its
   point or, when another name is in the way there, a bit beside it - half a line up or
   down, a letter to the side. With the point alone there was no France, Germany, Japan or
   Egypt on a map with the whole world in view (a user's 1440p screen), and there is room
   for them. A few may go further, up to two lines: a wide name is right beside them, and
   they stay over their country or its coast. And which names are placed first: these keep
   their room when there is not enough for all. (Near the map's sides: as edgeNames does it.) */
var NAMES_FIRST = [ 'US', 'CA', 'BR', 'GB', 'FR', 'DE', 'RU', 'CN', 'IN', 'AU', 'SE', 'FI', 'PL', 'UA', 'AE' ],
    NAMES_LAST = [ 'BE', 'PT', 'PG', 'CD', 'GQ', 'SZ', 'RW' ];
function countryPlaces(s) {
	function lit(l) { return [ 'literal', l ]; }
	function near(x) { return [ 'center', [ x, 0 ], 'top', [ x, 0.3 ], 'bottom', [ x, -0.3 ] ]; }
	function band(w, e) {
		return [ 'within', { type: 'Polygon', coordinates: [ [ [ w, -85 ], [ e, -85 ], [ e, 85 ], [ w, 85 ], [ w, -85 ] ] ] } ];
	}
	var code = [ 'get', 'iso_a2' ], right = lit([ 'right', [ 0, 0 ] ]), left = lit([ 'left', [ 0, 0 ] ]);
	var all = near(0).concat([ 'center', [ 0.8, 0 ], 'center', [ -0.8, 0 ], 'top', [ 0.8, 0.3 ], 'bottom', [ 0.8, -0.3 ], 'top', [ -0.8, 0.3 ], 'bottom', [ -0.8, -0.3 ] ]);
	/* (further under it, further above it) */
	function down(l) { return l.reduce(function(o, y) { return o.concat([ 'top', [ 0, y ] ]); }, []); }
	function up(l) { return l.reduce(function(o, y) { return o.concat([ 'bottom', [ 0, -y ] ]); }, []); }
	var places = [ 'match', code,
		'GB', lit(up([ 0.3 ]).concat(all)),                   /* (Britain's a bit up and France's a bit down: room for Germany's) */
		'FR', lit([ 'top', [ -0.4, 0.3 ] ].concat(all)),
		[ 'PH', 'SA' ], lit(down([ 0.3 ]).concat(all)),       /* (...for Vietnam's and Egypt's) */
		'KR', lit(all.concat([ 'center', [ 1.4, 0 ] ])),
		[ 'IT', 'JP' ], lit(all.concat(down([ 0.7, 1.2, 1.8 ]))),
		'EG', lit(all.concat(up([ 0.6, 0.9, 1.2, 1.8 ]))),
		[ 'CL', 'VN' ], lit(all.concat(up([ 0.7, 1.2 ]), down([ 0.7, 1.2 ]))),
		lit(all) ];
	(s.layers || []).forEach(function(l) {
		var o = l.layout;
		if (l.type !== 'symbol' || l['source-layer'] !== 'place' || !/country/i.test(l.id) || !o || !o['text-field'] || o['icon-image'] ||
		    o['text-anchor'] || o['text-variable-anchor'] || o['text-offset'] || (o['symbol-placement'] || 'point') !== 'point')
			return;
		o['text-variable-anchor-offset'] = [ 'step', [ 'zoom' ],
			[ 'case', band(168, 180), right, band(-180, -168), left, places ],
			1, [ 'case', band(173, 180), right, band(-180, -173), left, band(169, 173), lit(near(-0.7)), band(-173, -169), lit(near(0.7)), places ],
			4, lit([ 'center', [ 0, 0 ] ]) ];
		if (o['symbol-sort-key'] === undefined)
			o['symbol-sort-key'] = [ 'match', code, NAMES_FIRST, 0, NAMES_LAST, 2, 1 ];
	});
	return s;
}

/* Use the provider's place points and fonts. At world scale, leave country
 * names priority over continents and avoid repeating multi-line names. */
function addExtraLabels(s) {
	var like = null, data = JSON.parse(JSON.stringify(EXTRA_LABELS)), regions = regionNames(mapLocale());
	var hasContinents = false;
	(s.layers || []).forEach(function(l) {
		if (l.type !== 'symbol' || !l.layout) return;
		if (/continent/i.test(l.id)) hasContinents = true;
		if (/country/i.test(l.id) && l.layout['text-font']) {
			if (!like) like = l;
			var field = l.layout['text-field'];
			if (!mapLang() && l['source-layer'] === 'place' && Array.isArray(field) && field[0] === 'case' &&
			    JSON.stringify(field).indexOf('["zoom"]') < 0)
				l.layout['text-field'] = [ 'step', [ 'zoom' ], [ 'coalesce', [ 'get', 'name_en' ], field ], 3, field ];
		}
	});
	if (!like || !s.glyphs)
		return s;
	if (regions) data.features.forEach(function(f) {
		var code = f.properties.abbr || 'AQ';
		if ((code === 'AQ' || code === 'PR') && regions[code]) f.properties.name = regions[code];
	});
	if (!hasContinents && like.source && like['source-layer'] === 'place') {
		var names = [ 'North America', 'South America', 'Europe', 'Africa', 'Asia', 'Oceania' ];
		var lang = mapLang(), keys = lang ? MAP_NAME_KEYS[lang] || [ 'name:' + lang ] : [];
		var major = {
			id: 'lf-label-continents', type: 'symbol', source: like.source, 'source-layer': 'place', maxzoom: 2.5,
			filter: [ 'all', [ '==', [ 'get', 'class' ], 'continent' ], [ 'in', [ 'get', 'name_en' ], [ 'literal', names ] ] ],
			layout: { 'text-field': [ 'coalesce' ].concat(keys.concat([ 'name_en', 'name' ]).map(function(k) { return [ 'get', k ]; })),
			          'text-font': like.layout['text-font'], 'text-size': 12, 'text-letter-spacing': 0.12, 'text-transform': 'uppercase' },
			paint: { 'text-color': (like.paint || {})['text-color'] || '#555', 'text-halo-color': (like.paint || {})['text-halo-color'] || '#fff',
			         'text-halo-width': Math.max(1.2, +(like.paint || {})['text-halo-width'] || 0), 'text-halo-blur': +(like.paint || {})['text-halo-blur'] || 0 }
		};
		s.layers.splice(s.layers.indexOf(like), 0, major);
	}
	s.sources['lf-labels'] = { type: 'geojson', data: data };
	s.layers.push({
		id: 'lf-label-continent', type: 'symbol', source: 'lf-labels', maxzoom: 6,
		filter: [ '!', [ 'has', 'abbr' ] ],
		layout: { 'text-field': [ 'get', 'name' ], 'text-font': like.layout['text-font'], 'text-size': 14,
		          'text-letter-spacing': 0.15, 'text-transform': 'uppercase', 'text-allow-overlap': true },
		paint: {
			'text-color': (like.paint && like.paint['text-color']) || '#555',
			'text-halo-color': (like.paint && like.paint['text-halo-color']) || '#fff',
			'text-halo-width': (like.paint && like.paint['text-halo-width']) || 1.2,
			'text-halo-blur': (like.paint && like.paint['text-halo-blur']) || 0
		}
	});
	return s;
}
/* View → States: the borders of states and provinces, and these ones named by
   their short form (the basemap has the names; the short forms are ours). Each
   set only counts inside its country's area: the same name is a state elsewhere
   too (Florida in Uruguay, Montana in Bulgaria, Amazonas in Colombia ...). */
function box(w, s, e, n) { return { type: 'Polygon', coordinates: [ [ [ w, s ], [ e, s ], [ e, n ], [ w, n ], [ w, s ] ] ] }; }
var STATE_SETS = [
	{ /* United States and Canada (Alaska, Hawaii and Puerto Rico included) */
	  area: box(-180, 15, -50, 85),
	  abbr: {
		'Alabama': 'AL', 'Alaska': 'AK', 'Arizona': 'AZ', 'Arkansas': 'AR', 'California': 'CA', 'Colorado': 'CO', 'Connecticut': 'CT',
		'Delaware': 'DE', 'District of Columbia': 'DC', 'Florida': 'FL', 'Georgia': 'GA', 'Hawaii': 'HI', 'Idaho': 'ID', 'Illinois': 'IL',
		'Indiana': 'IN', 'Iowa': 'IA', 'Kansas': 'KS', 'Kentucky': 'KY', 'Louisiana': 'LA', 'Maine': 'ME', 'Maryland': 'MD',
		'Massachusetts': 'MA', 'Michigan': 'MI', 'Minnesota': 'MN', 'Mississippi': 'MS', 'Missouri': 'MO', 'Montana': 'MT',
		'Nebraska': 'NE', 'Nevada': 'NV', 'New Hampshire': 'NH', 'New Jersey': 'NJ', 'New Mexico': 'NM', 'New York': 'NY',
		'North Carolina': 'NC', 'North Dakota': 'ND', 'Ohio': 'OH', 'Oklahoma': 'OK', 'Oregon': 'OR', 'Pennsylvania': 'PA',
		'Rhode Island': 'RI', 'South Carolina': 'SC', 'South Dakota': 'SD', 'Tennessee': 'TN', 'Texas': 'TX', 'Utah': 'UT',
		'Vermont': 'VT', 'Virginia': 'VA', 'Washington': 'WA', 'West Virginia': 'WV', 'Wisconsin': 'WI', 'Wyoming': 'WY',
		'Puerto Rico': 'PR',
		'Alberta': 'AB', 'British Columbia': 'BC', 'Manitoba': 'MB', 'New Brunswick': 'NB', 'Newfoundland and Labrador': 'NL',
		'Northwest Territories': 'NT', 'Nova Scotia': 'NS', 'Nunavut': 'NU', 'Ontario': 'ON', 'Prince Edward Island': 'PE',
		'Quebec': 'QC', 'Québec': 'QC', 'Saskatchewan': 'SK', 'Yukon': 'YT'
	  } },
	{ /* Australia */
	  area: box(110, -45, 155, -9),
	  abbr: {
		'New South Wales': 'NSW', 'Victoria': 'VIC', 'Queensland': 'QLD', 'South Australia': 'SA', 'Western Australia': 'WA',
		'Tasmania': 'TAS', 'Northern Territory': 'NT', 'Australian Capital Territory': 'ACT'
	  } },
	{ /* Brazil (its outline, roughly: Colombia's and Venezuela's Amazonas stay out) */
	  area: { type: 'Polygon', coordinates: [ [ [ -74, -12 ], [ -74, -7 ], [ -70, -4.5 ], [ -69.5, -1 ], [ -67.5, 1.2 ], [ -63.5, 1.5 ],
		[ -62, 4.5 ], [ -60, 5.5 ], [ -50, 5 ], [ -33, -3 ], [ -33, -20 ], [ -48, -30 ], [ -54, -35 ], [ -58, -30 ], [ -58, -20 ],
		[ -62, -16 ], [ -66, -11 ], [ -74, -12 ] ] ] },
	  abbr: {
		'Acre': 'AC', 'Alagoas': 'AL', 'Amapá': 'AP', 'Amazonas': 'AM', 'Bahia': 'BA', 'Ceará': 'CE', 'Federal District': 'DF',
		'Distrito Federal': 'DF', 'Espírito Santo': 'ES', 'Goiás': 'GO', 'Maranhão': 'MA', 'Mato Grosso': 'MT',
		'Mato Grosso do Sul': 'MS', 'Minas Gerais': 'MG', 'Pará': 'PA', 'Paraíba': 'PB', 'Paraná': 'PR', 'Pernambuco': 'PE',
		'Piauí': 'PI', 'Rio de Janeiro': 'RJ', 'Rio Grande do Norte': 'RN', 'Rio Grande do Sul': 'RS', 'Rondônia': 'RO',
		'Roraima': 'RR', 'Santa Catarina': 'SC', 'São Paulo': 'SP', 'Sergipe': 'SE', 'Tocantins': 'TO'
	  } }
];

/* a state's short form: the set whose area it is in, by its English name */
function stateAbbrExpr() {
	var name = [ 'coalesce', [ 'get', 'name_en' ], [ 'get', 'name' ] ], text = [ 'case' ], show = [ 'any' ];
	STATE_SETS.forEach(function(set) {
		var match = [ 'match', name ], names = Object.keys(set.abbr);
		names.forEach(function(n) { match.push(n, set.abbr[n]); });
		match.push('');
		text.push([ 'within', set.area ], match);
		show.push([ 'all', [ 'within', set.area ], [ 'in', name, [ 'literal', names ] ] ]);
	});
	text.push('');
	return { text: text, filter: [ 'all', [ '==', [ 'get', 'class' ], 'state' ], show ] };
}

/* the States layers, styled for the theme: state lines under the names, the
   short forms on top (hidden until View → States is on; the short forms are
   names, so they also follow View → Place names) */
function addStateLayers(s, theme, on, names) {
	var src = null, like = null, firstSymbol = -1, m, ex, state;
	Object.keys(s.sources || {}).forEach(function(k) {
		if (!src && s.sources[k].type === 'vector')
			src = k;
	});
	(s.layers || []).forEach(function(l, i) {
		if (l.type === 'symbol' && firstSymbol < 0)
			firstSymbol = i;
		if (l.type === 'symbol' && l['source-layer'] === 'place' && /state/i.test(l.id) && l.layout && l.layout['text-field'])
			state = l;
		if (!like && l.type === 'symbol' && /country/.test(String(l.id).toLowerCase()) && l.layout && l.layout['text-font'])
			like = l;
	});
	if (!src)
		return s;
	m = theme.map || (theme.satellite ? { border: '#f1f5f9', label: '#ffffff', halo: '#0b0b0c' }
	                                  : { border: '#9aa1ab', label: '#4b5563', halo: '#ffffff' });
	var vis = on ? 'visible' : 'none', rim = theme.satellite ? PHOTO_RIM : { color: m.halo, width: 1.4, blur: 0 };
	var line = {
		id: 'lf-state-lines', type: 'line', source: src, 'source-layer': 'boundary', minzoom: 1,
		filter: [ 'all', [ '==', [ 'get', 'admin_level' ], 4 ], [ '!=', [ 'get', 'maritime' ], 1 ] ],
		layout: { 'visibility': vis, 'line-join': 'round' },
		paint: { 'line-color': m.border, 'line-opacity': 0.75, 'line-dasharray': [ 3, 2 ],
		         'line-width': [ 'interpolate', [ 'linear' ], [ 'zoom' ], 2, 0.6, 6, 1.2, 10, 1.8 ] }
	};
	if (firstSymbol < 0)
		s.layers.push(line);
	else
		s.layers.splice(firstSymbol, 0, line);
	if (!like || !s.glyphs)
		return s;
	ex = stateAbbrExpr();
	/* OpenFreeMap's state layer omits features classed as provinces until
	 * label_other takes over at zoom 8. When abbreviations are on, keep the
	 * original, localized names for every point without a short form. */
	if (state) {
		if (JSON.stringify(state.filter) === '["==",["get","class"],"state"]' && state.maxzoom === 8)
			state.filter = [ 'in', [ 'get', 'class' ], [ 'literal', [ 'state', 'province' ] ] ];
		var full = JSON.parse(JSON.stringify(state));
		full.id = 'lf-state-full';
		full.layout.visibility = on && names !== false ? 'visible' : 'none';
		full.filter = [ 'all', state.filter || true, [ '!', ex.filter ] ];
		state.layout.visibility = !on && names !== false ? 'visible' : 'none';
		s.layers.splice(s.layers.indexOf(state), 0, full);
	}
	if (s.sources['lf-labels']) {
		s.layers.splice(firstSymbol + 1, 0, {
			id: 'lf-state-extra', type: 'symbol', source: 'lf-labels', minzoom: 3, maxzoom: 8,
			filter: [ 'has', 'abbr' ],
			layout: { 'visibility': names !== false ? 'visible' : 'none', 'text-field': [ 'get', on ? 'abbr' : 'name' ],
			          'text-font': like.layout['text-font'], 'text-size': 12, 'text-padding': 1,
			          'text-variable-anchor': [ 'center', 'top', 'bottom', 'left', 'right', 'bottom-left', 'bottom-right' ],
			          'text-radial-offset': 1.9 },
			paint: { 'text-color': m.label, 'text-halo-color': rim.color, 'text-halo-width': rim.width, 'text-halo-blur': rim.blur }
		});
	}
	s.layers.push({
		id: 'lf-state-labels', type: 'symbol', source: src, 'source-layer': 'place', minzoom: 2,
		filter: ex.filter,
		layout: { 'visibility': on && names !== false ? 'visible' : 'none', 'text-field': ex.text, 'text-font': like.layout['text-font'],
		          'text-size': [ 'interpolate', [ 'linear' ], [ 'zoom' ], 2, 10, 5, 13, 8, 16 ],
		          'text-letter-spacing': 0.08, 'text-padding': 1 },
		paint: { 'text-color': m.label, 'text-halo-color': rim.color, 'text-halo-width': rim.width, 'text-halo-blur': rim.blur }
	});
	return s;
}

var DEFAULT_RADIUS_KM = 500;
var KM_PER_MILE = 1.609344;
var EARTH_KM = 6371.0088;
var BIG_CIRCLE_KM = 3000;   /* a circle this wide looks squeezed on the globe: the panel says why */
var MAX_ROWS = 300;
/* location pin for home, drawn in the theme's circle colour (no shadow box behind it) */
var PIN_PATH = 'M12 1.5C7.6 1.5 4 5 4 9.4c0 5.9 8 13.1 8 13.1s8-7.2 8-13.1C20 5 16.4 1.5 12 1.5z';
function pinSvg(color, size, outline) {
	return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="' + size + '" height="' + size + '" aria-hidden="true" style="display:block;overflow:visible">' +
		'<path fill="' + color + '"' + (outline ? ' stroke="#ffffff" stroke-width="1.3" stroke-linejoin="round"' : '') + ' d="' + PIN_PATH + '"/>' +
		'<circle cx="12" cy="9.4" r="3" fill="#ffffff"/></svg>';
}
/* which learned servers to show: seconds since last seen (0 = all) */
var RANGES = [ [ 'active', 20 * 60 ], [ 'hour', 3600 ], [ 'day', 86400 ], [ 'all', 0 ] ];

/* LuCI evaluates views as classic scripts; keep the import() out of the parser's way */
var importModule = new Function('url', 'return import(url);');
var maplibrePromise = null;
var baseStylePromise = null;

var callRevert = rpc.declare({
	object: 'uci',
	method: 'revert',
	params: [ 'config' ]
});

var callServiceList = rpc.declare({
	object: 'service',
	method: 'list',
	params: [ 'name' ],
	expect: { '': {} }
});

/* ------------------------------------------------------------- loading */

function addCssText(text) {
	if (document.getElementById('lf-maplibre-css'))
		return;
	var st = document.createElement('style');
	st.id = 'lf-maplibre-css';
	st.textContent = text;
	document.head.appendChild(st);
}

/* The map library's code runs inside the router's admin page, so it may
 * only run when it is exactly the published release: each file is downloaded,
 * its SHA-256 compared with these (MapLibre GL JS 6.15.0 from npm - the same
 * files unpkg and jsDelivr serve), and only then started (from a blob: copy of
 * the checked bytes). A changed copy on a CDN is refused; the next CDN is tried. */
var MAPLIBRE_SHA256 = {
	'maplibre-gl.mjs': 'QRmLI2eafYiSGDQIu+8uq9x0dFvrkCYfa+D2YLeusv0=',
	'maplibre-gl-worker.mjs': 'HGkGY2gzGq5jln7SSpr/z5Ys9V/MbY9TKosED3NtvPo=',
	'maplibre-gl.css': 'qQeYoZUwF3kOWQ9+G9Nf8QOopCY5cstHKQt4rfhvjCA='
};

/* SHA-256 (base64) of an ArrayBuffer. The browser's own on https; router
 * pages are usually plain http, where it doesn't exist - then this one */
function sha256(buf) {
	var subtle = window.crypto && window.crypto.subtle;
	if (subtle && window.isSecureContext)
		return subtle.digest('SHA-256', buf).then(b64);
	return Promise.resolve(b64(sha256js(new Uint8Array(buf))));

	function b64(ab) {
		var b = new Uint8Array(ab), s = '', i;
		for (i = 0; i < b.length; i++) s += String.fromCharCode(b[i]);
		return window.btoa(s);
	}
}

function sha256js(m) {
	var K = [ 0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
		0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
		0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
		0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
		0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
		0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
		0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
		0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2 ];
	var H = [ 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19 ];
	var n = m.length, total = ((n + 9 + 63) >> 6) << 6, p = new Uint8Array(total), w = new Int32Array(64), dv, i, j;
	var a, b, c, d, e, f, g, h, t1, t2, out;
	p.set(m);
	p[n] = 0x80;
	dv = new DataView(p.buffer);
	dv.setUint32(total - 8, Math.floor(n / 0x20000000));
	dv.setUint32(total - 4, (n << 3) >>> 0);
	for (i = 0; i < total; i += 64) {
		for (j = 0; j < 16; j++) w[j] = dv.getInt32(i + j * 4);
		for (j = 16; j < 64; j++) {
			a = w[j - 15]; b = w[j - 2];
			w[j] = (((a >>> 7) | (a << 25)) ^ ((a >>> 18) | (a << 14)) ^ (a >>> 3)) + w[j - 16] +
				(((b >>> 17) | (b << 15)) ^ ((b >>> 19) | (b << 13)) ^ (b >>> 10)) + w[j - 7] | 0;
		}
		a = H[0]; b = H[1]; c = H[2]; d = H[3]; e = H[4]; f = H[5]; g = H[6]; h = H[7];
		for (j = 0; j < 64; j++) {
			t1 = h + (((e >>> 6) | (e << 26)) ^ ((e >>> 11) | (e << 21)) ^ ((e >>> 25) | (e << 7))) + ((e & f) ^ (~e & g)) + K[j] + w[j] | 0;
			t2 = (((a >>> 2) | (a << 30)) ^ ((a >>> 13) | (a << 19)) ^ ((a >>> 22) | (a << 10))) + ((a & b) ^ (a & c) ^ (b & c)) | 0;
			h = g; g = f; f = e; e = d + t1 | 0; d = c; c = b; b = a; a = t1 + t2 | 0;
		}
		H[0] = H[0] + a | 0; H[1] = H[1] + b | 0; H[2] = H[2] + c | 0; H[3] = H[3] + d | 0;
		H[4] = H[4] + e | 0; H[5] = H[5] + f | 0; H[6] = H[6] + g | 0; H[7] = H[7] + h | 0;
	}
	out = new Uint8Array(32);
	dv = new DataView(out.buffer);
	for (j = 0; j < 8; j++) dv.setUint32(j * 4, H[j] >>> 0);
	return out.buffer;
}

/* one file, checked: resolves with its bytes, rejects when it isn't the release */
function fetchChecked(base, name) {
	var want = (window.LF_TEST_MAPLIBRE_SHA256 || MAPLIBRE_SHA256)[name];
	return window.fetch(base + '/' + name, { credentials: 'omit', cache: 'force-cache' }).then(function(r) {
		if (!r.ok)
			throw new Error('HTTP ' + r.status + ' for ' + name);
		return r.arrayBuffer();
	}).then(function(buf) {
		return sha256(buf).then(function(got) {
			if (want !== '*' && got !== want) {
				noteError('load', 'map library ' + name + ' from ' + base + ' is not the published release (SHA-256 ' + got + ') - refused');
				throw new Error(name + ' from ' + base + ' failed its integrity check');
			}
			return buf;
		});
	});
}

function loadMaplibre() {
	if (maplibrePromise)
		return maplibrePromise;

	maplibrePromise = MAPLIBRE_BASES.reduce(function(chain, base) {
		return chain.catch(function() {
			return Promise.all([ fetchChecked(base, 'maplibre-gl.mjs'), fetchChecked(base, 'maplibre-gl-worker.mjs'),
				fetchChecked(base, 'maplibre-gl.css') ]).then(function(files) {
				var main = URL.createObjectURL(new Blob([ files[0] ], { type: 'text/javascript' }));
				var worker = URL.createObjectURL(new Blob([ files[1] ], { type: 'text/javascript' }));
				return importModule(main).then(function(ml) {
					if (!ml || typeof ml.Map !== 'function')
						throw new Error('MapLibre did not load from ' + base);
					/* (started from a blob: copy it can't find its worker by itself) */
					if (typeof ml.setWorkerUrl === 'function')
						ml.setWorkerUrl(worker);
					addCssText(new TextDecoder().decode(files[2]));
					return ml;
				});
			});
		});
	}, Promise.reject(new Error('start')));

	maplibrePromise.catch(function() { maplibrePromise = null; });
	return maplibrePromise;
}

/* The router command with a long list of addresses after it, in as many runs
 * as it takes. OpenWrt's rpcd refuses a command whose words come to 1024
 * characters or more, or 255 words ("Permission denied"): about 60
 * addresses - deleting a few hundred chosen servers at once did nothing.
 * One run after another; the first that fails stops the rest. Resolves to
 * every run's answer, in order. */
var EXEC_LINE_MAX = 1000, EXEC_ARGS_MAX = 250;

function execList(cmd, head, items) {
	var runs = [], run = [], len = cmd.length + head.join(' ').length + 1;
	(items || []).forEach(function(it) {
		it = String(it);
		if (run.length && (len + 1 + it.length >= EXEC_LINE_MAX || head.length + run.length + 2 >= EXEC_ARGS_MAX)) {
			runs.push(run);
			run = [];
			len = cmd.length + head.join(' ').length + 1;
		}
		run.push(it);
		len += 1 + it.length;
	});
	runs.push(run);
	var out = [];
	return runs.reduce(function(p, r) {
		return p.then(function(last) {
			if (last && last.code !== 0)
				return last;
			return fs.exec(cmd, head.concat(r)).then(function(res) { out.push(res); return res; });
		});
	}, Promise.resolve(null)).then(function() { return out; });
}

/* The globe's edge on the panel's side. MapLibre (this release) picks the map
 * tiles in view with a view volume whose far end it pulls in to the horizon -
 * by one corner's angle for all four corners. With the view off-centre (the
 * map's padding, which keeps the middle of the view clear of the panel) the
 * corners' angles differ: that far end tilted towards the camera on the
 * panel's side, the tiles at the globe's edge there were left out, and a slice
 * of the globe went missing as it turned. Off-centre, the volume keeps its
 * full depth instead - the horizon is still checked tile by tile, as before;
 * centred, MapLibre's own. (Its insides, of the one release the page loads -
 * MAPLIBRE_VERSION, checked by its SHA-256 - and left alone if not found.) */
function fixGlobeTiles(map) {
	var tr = map && map._camera && map._camera.transform,
	    vt = tr && tr._verticalPerspectiveTransform,
	    proto = vt && Object.getPrototypeOf(vt), calc;
	if (!proto || typeof proto._calcMatrices !== 'function')
		return false;
	if (!proto.lfFullDepth) {
		calc = proto._calcMatrices;
		proto._calcMatrices = function() {
			var r = calc.apply(this, arguments), inv, f, off, m;
			try {
				inv = this._globeViewProjMatrixF64Inverted;
				f = this._cachedFrustum;
				off = this.centerOffset;
				if (inv && f && off && (off.x || off.y) && f.constructor &&
				    typeof f.constructor.fromInvProjectionMatrix === 'function') {
					/* (built as MapLibre builds it - depth flipped - less the horizon) */
					m = Array.prototype.slice.call(inv);
					m[8] = -m[8]; m[9] = -m[9]; m[10] = -m[10]; m[11] = -m[11];
					this._cachedFrustum = f.constructor.fromInvProjectionMatrix(m, 1, 0, undefined, true);
				}
			}
			catch (e) {
				this._cachedFrustum = f || this._cachedFrustum;   /* (MapLibre's own, then) */
			}
			return r;
		};
		proto.lfFullDepth = true;
	}
	/* (the globe now in view: worked out again, this way) */
	try {
		if (typeof tr._calcMatrices === 'function')
			tr._calcMatrices();
	}
	catch (e) {}
	return true;
}

/* MapLibre reduces camera zoom by log2(cos(latitude)) when turning towards
 * a pole. The globe stays the same size, but the overview can drop from
 * eight photos across the world to one. Select tiles for the displayed
 * globe size. Cap the correction at 16 photos (or 8 vector tiles) across
 * and leave closer, variable-detail views to the renderer. */
function globeOverview(map, source, ids, zoom) {
	var photo = source.type === 'raster', limit = photo ? 4 : 3;
	if (!Array.isArray(ids) || !ids.length || !(zoom <= limit) ||
	    typeof map.getProjection !== 'function' || typeof map.coveringTiles !== 'function' ||
	    (map.getProjection() || {}).type !== 'globe')
		return false;
	var lat = Math.min(85.051129, Math.abs(map.getCenter().lat)), z = map.getZoom();
	/* Avoid switching levels on floating-point noise at a zoom boundary. */
	var level = z - Math.log2(Math.cos(lat * Math.PI / 180)) + 1e-6;
	var target = Math.min(limit, source.maxzoom, photo ? Math.round(level + 1) : Math.floor(level));
	if (target > zoom) {
		/* Ask the renderer for visible tiles at this level, keeping its horizon
		 * and wrap checks. Its raster fade pass uses the same array afterwards. */
		var tiles = map.coveringTiles({ tileSize: 512 * Math.pow(2, z - target), roundZoom: true, maxzoom: target });
		if (typeof source.hasTile === 'function')
			tiles = tiles.filter(function(tile) { return source.hasTile(tile); });
		if (tiles.length) {
			ids.length = 0;
			for (var i = 0; i < tiles.length; i++) ids.push(tiles[i]);
		}
	}
	return true;
}

/* MapLibre 6.15.0 searches for parent tiles in the current view, even when
 * a pan has just moved one to its cache. Reuse cached parents during that
 * synchronous search. A quick turn can bring a whole unseen hemisphere into
 * view. Only on the globe, allow a world tile to cover gaps as detail loads. */
function useCachedMapTiles(map) {
	var managers = map.style && map.style.tileManagers;
	Object.keys(managers || {}).forEach(function(id) {
		var tm = managers[id], get = tm.getTile, retain = tm._updateRetainedTiles, source = tm._source;
		var raster = source && source.type === 'raster' && (id === 'satellite' || id === 'osm');
		if (!source || (source.type !== 'vector' && !raster) || tm.lfCachedParents ||
		    typeof get !== 'function' || typeof retain !== 'function' ||
		    typeof tm._addTile !== 'function' || !tm._outOfViewCache ||
		    typeof tm._outOfViewCache.has !== 'function')
			return;

		tm._updateRetainedTiles = function(ids, zoom) {
			var globe = globeOverview(map, source, ids, zoom);
			if (raster && !globe) return retain.apply(this, arguments);
			var previous = this.getTile;
			this.getTile = function(tileId) {
				var tile = get.call(this, tileId);
				if (tile) return tile;
				if (this._outOfViewCache.has(tileId) ||
				    (globe && tileId.overscaledZ === 0 && source.minzoom === 0 &&
				     (typeof source.hasTile !== 'function' || source.hasTile(tileId))))
					return this._addTile(tileId);
			};
			try { return retain.apply(this, arguments); }
			finally { this.getTile = previous; }
		};
		tm.lfCachedParents = true;
	});
}

function loadBaseStyle() {
	if (!baseStylePromise)
		baseStylePromise = fetch(MAP_STYLE).then(function(res) {
			if (!res.ok)
				throw new Error('HTTP ' + res.status);
			return res.json();
		}).catch(function() {
			return null;   /* use the raster fallback */
		});
	return baseStylePromise;
}

/* --------------------------------------------------------------- themes */

/* The thin letters of towns, streets and seas are strokes narrower than a pixel at
   the map's sizes: the screen shows them as a mix of their colour and the map
   behind them - much paler than the colour itself. With an edge in that same
   colour they are solid. */
function boldType(l) { return /bold/i.test(JSON.stringify((l.layout || {})['text-font'] || '')); }

/* how wide an edge (pixels): capitals, which are bold, just enough not to look weaker
   than the towns around them; none for the big bold names of countries and
   continents - they keep a dark or light rim, borders run right through them */
function edgeWidth(l, water) {
	if (!boldType(l)) return water ? 0.3 : 0.2;
	return /capital|city|town|village/i.test(String(l.id)) ? 0.05 : 0;
}

function solidName(p, color, edge) {
	p['text-color'] = color;
	p['text-halo-color'] = color;
	p['text-halo-width'] = edge;
	delete p['text-halo-blur'];
}

/* the number on a road sign: the sign is a white picture in every style, so the
   number stays dark - in the light colour of a dark map's names the signs were blank */
function roadSign(l) { return /shield/i.test(String(l.id)); }

/* Recolour a vector style for a theme: every layer gets a flat colour picked
 * from its role (water, roads, borders, labels ...). Widths, zoom ranges and
 * filters are kept. Camera keys are dropped so a style switch never moves the map. */
/* Antarctica (all land south of 60 degrees) and Greenland in a colour of their own: laid over
   the land and under the sea, which cuts them out along their coasts at every zoom */
var ICE_LANDS = { type: 'FeatureCollection', features: [ [ [ -180, -60 ], [ -180, -90 ], [ 180, -90 ], [ 180, -60 ], [ -180, -60 ] ],
	[ [ -73.9, 78 ], [ -73.5, 75.7 ], [ -68, 75.6 ], [ -63, 75 ], [ -59.5, 72 ], [ -57, 68 ], [ -54, 63 ], [ -50, 59.8 ], [ -43.6, 59.2 ], [ -38, 60.5 ], [ -31, 66.4 ], [ -20.5, 69.2 ],
	  [ -16, 71.3 ], [ -9, 76 ], [ -9, 82.5 ], [ -20, 84.4 ], [ -40, 84.4 ], [ -52, 83.1 ], [ -57.6, 82.35 ], [ -61.6, 81.75 ], [ -64.3, 81.1 ], [ -66.7, 80.6 ], [ -67.6, 80.1 ],
	  [ -69.2, 79.4 ], [ -71.5, 78.85 ], [ -73.4, 78.45 ], [ -73.9, 78 ] ] ].map(function(r) { return { type: 'Feature', properties: {}, geometry: { type: 'Polygon', coordinates: [ r ] } }; }) };
function addIce(s, color) {
	var at = s.layers.findIndex(function(l) { return l.type !== 'background'; });
	s.sources['lf-ice'] = { type: 'geojson', data: ICE_LANDS };
	s.layers.splice(at < 0 ? s.layers.length : at, 0, { id: 'lf-ice', type: 'fill', source: 'lf-ice', paint: { 'fill-color': color, 'fill-antialias': false } });
}

function themedStyle(base, theme) {
	var s = JSON.parse(JSON.stringify(base)), m = theme.map;

	[ 'center', 'zoom', 'bearing', 'pitch' ].forEach(function(k) { delete s[k]; });
	/* No ice fills (in every theme). The basemap's glacier and ice-shelf layers
	   are see-through, end at zoom 8, take other shapes at each zoom and have no
	   ice shelves below zoom 2: zooming in and out, Antarctica changed shade
	   and its big ice shelves (Ross, Ronne) came and went - and with the world
	   narrower than the map, the Ross Ice Shelf, which reaches the world's ends
	   (180 degrees), showed as a tall straight cut there. Without them the ice
	   is the land's colour and the ice shelves the sea's at every zoom up to 8. */
	s.layers = (s.layers || []).filter(function(l) {
		return !(l.type === 'fill' && l['source-layer'] === 'landcover' && /ice|glacier/.test(String(l.id).toLowerCase()));
	});
	if (!m) {
		(s.layers || []).forEach(function(l) {
			var id = String(l.id).toLowerCase(), n = theme.names || {}, water = !!n.water && /water|ocean|marine/.test(id), edge = edgeWidth(l, water), p;
			if (l.type !== 'symbol' || !l.layout || !l.layout['text-field'] || roadSign(l) || !edge)
				return;
			p = l.paint = l.paint || {};
			solidName(p, water ? n.water : (/path/.test(id) && n.path) || p['text-color'] || '#000000', edge);
		});
		return s;
	}

	function role(id) {
		if (/water|ocean|sea|lake|river|marine|bay/.test(id)) return 'water';
		if (/boundary|admin|border/.test(id)) return 'border';
		if (/road|highway|street|transport|tunnel|bridge|rail|aeroway|path|ferry/.test(id)) return 'road';
		if (/building/.test(id)) return 'building';
		if (/park|landcover|landuse|wood|grass|forest|ice|glacier|sand|wetland|national|cemetery|hospital|school|residential|industrial|farm|scrub/.test(id)) return 'landuse';
		return 'land';
	}

	(s.layers || []).forEach(function(l) {
		var id = String(l.id).toLowerCase(), r = role(id), p = l.paint = l.paint || {};
		switch (l.type) {
		case 'background':
			p['background-color'] = m.land;
			if (m.glass) p['background-opacity'] = m.glass;
			delete p['background-pattern'];
			break;
		case 'fill':
			p['fill-color'] = m[r];
			if ('fill-outline-color' in p) p['fill-outline-color'] = m[r];
			delete p['fill-pattern'];
			break;
		case 'line':
			p['line-color'] = m[r];
			delete p['line-pattern'];
			break;
		case 'symbol':
			if (roadSign(l)) {
				p['text-color'] = '#17181b';
				p['text-halo-width'] = 0;
				delete p['text-halo-color'];
				delete p['text-halo-blur'];
				break;
			}
			if (edgeWidth(l, r === 'water') && !theme.back)
				solidName(p, r === 'water' ? m.waterLabel : m.label, edgeWidth(l, r === 'water'));
			else {
				p['text-color'] = r === 'water' ? m.waterLabel : m.label;
				p['text-halo-color'] = m.glow && r !== 'water' ? m.glow : m.halo;
				/* (a halo darker than the names, whatever its tint: a bright glow right
				   behind bright letters washed their edges out) */
				if (m.glow && r !== 'water') {
					p['text-halo-width'] = 2;
					p['text-halo-blur'] = 0.8;
				}
				/* (over a backdrop, which can be bright, all names have a dark rim) */
				else if (theme.back) {
					p['text-halo-width'] = 2;
					p['text-halo-blur'] = 0.5;
				}
				else if (p['text-halo-width'] < 1.5 || 'text-halo-blur' in p) {
					p['text-halo-width'] = 1.5;
					p['text-halo-blur'] = 0.4;
				}
			}
			if (m.upper && l.layout && l.layout['text-field']) {
				l.layout['text-transform'] = 'uppercase';
				l.layout['text-letter-spacing'] = 0.12;
			}
			if ('icon-color' in p) p['icon-color'] = m.label;
			break;
		case 'fill-extrusion':
			p['fill-extrusion-color'] = m.building;
			break;
		case 'circle':
			p['circle-color'] = m.road;
			break;
		case 'hillshade':
			p['hillshade-shadow-color'] = m.halo;
			p['hillshade-highlight-color'] = m.landuse;
			p['hillshade-accent-color'] = m.halo;
			break;
		}
	});
	if (m.coast)
		addCoast(s, m.coast, m.water, theme.back);
	if (m.ice)
		addIce(s, m.ice);
	return s;
}

/* The names a readable size: the basemap's start at 9 pixels when the whole world
   is in view. Every size a name goes through while zooming is at least `min`,
   and `grow` times the basemap's own (phones: a little larger throughout). Seas
   and continents, spaced out, look a size larger as it is: one less. A road's
   number has to fit on its sign, a street's name on the street, and a state's
   short form in the state. */
function readableSize(l, min, grow) {
	var o = l.type === 'symbol' && l.layout && l.layout['text-field'] ? l.layout : {}, v = o['text-size'], i, most;
	most = o['icon-image'] ? 12 : /^line/.test(o['symbol-placement'] || '') || /^lf-state-(labels|extra)$/.test(l.id) ? 13 : min;
	if (min > most) {
		min = most;
		grow = 1;
	}
	else if (min > 13 && +o['text-letter-spacing'] >= 0.1)
		min--;
	function size(n) { return typeof n === 'number' ? Math.max(min, Math.round(n * grow * 10) / 10) : n; }
	if (typeof v === 'number')
		return size(v);
	if (!Array.isArray(v) || (v[0] !== 'interpolate' && v[0] !== 'step'))
		return null;
	v = v.slice();
	for (i = v[0] === 'step' ? 2 : 4; i < v.length; i += 2)
		v[i] = size(v[i]);
	return v;
}
function readableLabels(s, min, grow) {
	(s.layers || []).forEach(function(l) {
		var v = readableSize(l, min, grow);
		if (v !== null)
			l.layout['text-size'] = v;
	});
	return s;
}

/* The least size of a name (pixels) for a world this wide on the map, zoomed out: 11 in
   a small window, 15 where the world is 1300 pixels wide - a 1440p screen - and up to 18
   in full screen there. With 12 on every big map its names were small next to it. */
function nameSize(world) { return Math.max(11, Math.min(18, Math.round(8 + world / 190))); }
/* ...and with it how much larger than the basemap's own the others get: countries
   and cities stay larger than towns */
function nameGrow(min) { return min > 12 ? 1 + (min - 12) * 0.04 : 1; }

/* How finely the map is drawn. On a PC's monitor with one pixel to a point: twice as fine,
   and shown at its size - coasts, borders and dots without steps. Exactly twice, each of
   the screen's pixels made of four (1.8 times, to spare the graphics chip, blurred it all:
   a user's Borderless map), or, past FINE pixels in all, not. The screen's own where it is
   finer already, and where the browser draws without a graphics chip: that would only be
   slow. (null: MapLibre's own way) */
var FINE = 16e6;
function drawRatio(w, h, own, slow) {
	return !slow && w > 0 && h > 0 && own === 1 && w * h * 4 <= FINE ? 2 : null;
}
function softwareGl(canvas) {
	var gl, name, ext;
	try {
		gl = canvas.getContext('webgl2') || canvas.getContext('webgl');
		name = String(gl.getParameter(gl.RENDERER));
		if (/^(webkit|mozilla)/i.test(name) && (ext = gl.getExtension('WEBGL_debug_renderer_info')))
			name = String(gl.getParameter(ext.UNMASKED_RENDERER_WEBGL));
		return /swiftshader|llvmpipe|softpipe|software|basic render/i.test(name);
	}
	catch (e) { return true; }
}

/* What drawing the map takes here, in ms: the best of three frames (a pixel read back: the
   browser has to wait for it until the graphics chip is done). Past SLOW_FRAME the finer
   map would jerk when moved: the screen's own resolution then. */
var SLOW_FRAME = 25;
function frameTime(map) {
	var gl = map.getCanvas().getContext('webgl2'), best = 0, i, t;
	for (i = 0; gl && i < 3; i++) {
		t = window.performance.now();
		map.redraw();
		gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, new window.Uint8Array(4));
		t = window.performance.now() - t;
		best = i ? Math.min(best, t) : t;
	}
	return best;
}

/* Names as sharp as the page's own text. MapLibre lets a letter's edge fade over nearly two
   pixels: with a monitor's large pixels every name looked a bit out of focus (a user's
   1440p screen). EDGE: half as wide, enough to hide the steps. And where the map is drawn
   twice as fine (cell 2), a letter is still worked out once for each pixel of the screen:
   shrunk to half its size it would get soft again. Both are small changes in the programs
   MapLibre gives the graphics chip - where their text is another one, or the chip won't
   take them, the names stay as MapLibre draws them. */
var EDGE = 0.05;
function crispText(text, cell) {
	var edge = '0.105/u_device_pixel_ratio', at = 'vec2 tex=v_data0.xy;', c;
	if (text.indexOf('EDGE_GAMMA') < 0 || text.indexOf(edge) < 0)
		return text;
	c = cell > 1 && text.indexOf(at) >= 0 && text.indexOf('uniform bool u_is_text;') >= 0 ? cell : 1;
	text = text.replace(edge, (EDGE * c).toFixed(3) + '/u_device_pixel_ratio');
	return c === 1 ? text : text.replace(at, at + 'if (u_is_text) {vec2 lf_to=(floor(gl_FragCoord.xy/' + c.toFixed(1) + ')+0.5)*' + c.toFixed(1) +
		'-gl_FragCoord.xy;tex+=dFdx(tex)*lf_to.x+dFdy(tex)*lf_to.y;}');
}
/* The sea see-through, for the styles with a backdrop: MapLibre's program for filled shapes
   leaves out those in exactly the sea's colour. (It draws the sea first, over nothing, and the
   land only where the sea is not. Another text there: a sea in its plain dark colour.) */
function clearSea(text, hex) {
	var at = 'fragColor=color*opacity;';
	if (!hex || text.indexOf(at) < 0)
		return text;
	return text.replace(at, at + 'if (opacity==1.0 && distance(color,vec4(' + [ 1, 3, 5 ].map(function(i) { return (parseInt(hex.substr(i, 2), 16) / 255).toFixed(5); }).join() +
		',1.0))<0.003) fragColor=vec4(0.0);');
}
function crispNames(map, cell, sea) {
	var cache = map.painter && map.painter.programCache, gl, own, plain;
	try { gl = map.getCanvas().getContext('webgl2'); } catch (e) {}
	if (!gl || !cache || typeof cache.destroy !== 'function')
		return;
	own = gl.lfOwn || (gl.lfOwn = { source: gl.shaderSource, compile: gl.compileShader });
	plain = new window.WeakMap();
	gl.shaderSource = function(shader, text) {
		var t = clearSea(crispText(String(text), cell), sea);
		if (t !== text)
			plain.set(shader, text);
		return own.source.call(gl, shader, t);
	};
	gl.compileShader = function(shader) {
		own.compile.call(gl, shader);
		if (plain.has(shader) && !gl.getShaderParameter(shader, gl.COMPILE_STATUS)) {
			own.source.call(gl, shader, plain.get(shader));
			own.compile.call(gl, shader);
		}
	};
	cache.destroy();   /* (the programs made so far: made again when they are next used) */
	map.triggerRepaint();
}

/* a phone's width: the stylesheet's own limit for its phone layout */
function phoneWide() {
	try { return !!(window.matchMedia && window.matchMedia('(max-width:700px)').matches); } catch (e) { return false; }
}

/* glowing coastlines: the water's edge drawn twice - a soft wide glow and a
   thin bright line - right above the water. The map's sea is cut in two along
   the date line (180 degrees) from Fiji down to Antarctica, and that cut is an
   edge of the water too: it glowed as a line down the middle of the Pacific.
   Painted over in the sea's own colour there - open sea all the way, Fiji's
   islands (on the line) left out. With a see-through sea (back) thin strips of it do that,
   over the coastlines' layers: MapLibre draws such shapes first, and nothing under them. */
var DATE_LINE_SEA = [ [ 62, -15.5 ], [ -17.5, -85 ] ];

function addCoast(s, color, water, back) {
	var src = null, at = -1;
	Object.keys(s.sources || {}).forEach(function(k) {
		if (!src && s.sources[k].type === 'vector')
			src = k;
	});
	(s.layers || []).forEach(function(l, i) {
		if (l.type === 'fill' && l['source-layer'] === 'water')
			at = i;
	});
	if (!src || at < 0)
		return;
	s.layers.splice(at + 1, 0, {
		id: 'lf-coast-glow', type: 'line', source: src, 'source-layer': 'water',
		paint: { 'line-color': color, 'line-opacity': 0.35, 'line-blur': 3,
		         'line-width': [ 'interpolate', [ 'linear' ], [ 'zoom' ], 1, 2.5, 6, 5 ] }
	}, {
		id: 'lf-coast', type: 'line', source: src, 'source-layer': 'water',
		paint: { 'line-color': color, 'line-opacity': 0.9,
		         'line-width': [ 'interpolate', [ 'linear' ], [ 'zoom' ], 1, 0.6, 6, 1.2 ] }
	});
	if (!water)
		return;
	if (back) {
		[ [ 0, 3, 1.3 ], [ 3, 5, .34 ], [ 5, 8, .08 ], [ 8, 24, .012 ] ].forEach(function(z, i) {
			var c = [];
			[ -180, 180 ].forEach(function(lon) { DATE_LINE_SEA.forEach(function(r) {
				var a = Math.max(-180, lon - z[2]), b = Math.min(180, lon + z[2]);
				c.push([ [ [ a, r[0] ], [ b, r[0] ], [ b, r[1] ], [ a, r[1] ], [ a, r[0] ] ] ]);
			}); });
			s.sources['lf-dateline' + i] = { type: 'geojson', data: { type: 'Feature', properties: {}, geometry: { type: 'MultiPolygon', coordinates: c } } };
			s.layers.splice(at + 3 + i, 0, { id: 'lf-dateline' + i, type: 'fill', source: 'lf-dateline' + i, minzoom: z[0], maxzoom: z[1], paint: { 'fill-color': water, 'fill-antialias': false } });
		});
		return;
	}
	s.sources['lf-dateline'] = { type: 'geojson', data: { type: 'Feature', properties: {}, geometry: {
		type: 'MultiLineString', coordinates: [ 180, -180 ].reduce(function(a, lon) {
			return a.concat(DATE_LINE_SEA.map(function(r) { return [ [ lon, r[0] ], [ lon, r[1] ] ]; }));
		}, []) } } };
	s.layers.splice(at + 3, 0, {
		id: 'lf-coast-dateline', type: 'line', source: 'lf-dateline',
		paint: { 'line-color': water, 'line-width': [ 'interpolate', [ 'linear' ], [ 'zoom' ], 1, 6, 6, 9 ] }
	});
}

function rasterStyle(theme) {
	return {
		version: 8,
		sources: { osm: JSON.parse(JSON.stringify(RASTER_SOURCE)) },
		layers: [ { id: 'osm', type: 'raster', source: 'osm', paint: theme.raster ? JSON.parse(JSON.stringify(theme.raster)) : {} } ]
	};
}

/* Sentinel-2 cloudless imagery by EOX: free for non-commercial use with attribution */
var SATELLITE_SOURCE = {
	type: 'raster',
	tiles: [ 'https://tiles.maps.eox.at/wmts/1.0.0/s2cloudless-2020_3857/default/g/{z}/{y}/{x}.jpg' ],
	tileSize: 256,
	maxzoom: 14,
	attribution: '<a href="https://cloudless.eox.at" target="_blank" rel="noopener">EOxCloudless</a> by EOX IT Services GmbH (Contains modified Copernicus Sentinel data 2020)'
};

/* sharp close-ups: Esri World Imagery has sub-metre photos where Sentinel-2 stops at 10 m */
var SATELLITE_HD_SOURCE = {
	type: 'raster',
	tiles: [ 'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}' ],
	tileSize: 256,
	maxzoom: 19,
	attribution: 'Imagery &copy; <a href="https://www.esri.com" target="_blank" rel="noopener">Esri</a>, Maxar, Earthstar Geographics, and the GIS User Community'
};
var SATELLITE_HD_FROM = 10;   /* zoom where the close-up imagery takes over */

/* The imagery's top edge (85 degrees north) fading into the sea past it - the
   room above the world beside the panel, in the same colour: no line where
   the photo ends, whatever shade of the Arctic fill meets it. Strips from 84.4
   degrees north up, open sea all round (land ends at 83.7), each a little more
   of the sea's colour: even steps on the map, on a smooth curve. Without
   antialiasing, which would draw a faint line between strips. */
var POLAR_FADE_FROM = 84.4, POLAR_FADE_STEPS = 12;

function polarFade() {
	var feats = [], top = Math.PI, bot = mercY(POLAR_FADE_FROM), i, a, ring, lon, lat0, lat1;
	var lat = function(y) { return Math.round(toDeg(Math.atan(Math.sinh(y))) * 1e5) / 1e5; };
	for (i = 0; i < POLAR_FADE_STEPS; i++) {
		lat0 = lat(top - (top - bot) * i / POLAR_FADE_STEPS);
		lat1 = lat(top - (top - bot) * (i + 1) / POLAR_FADE_STEPS);
		a = 1 - (i + 0.5) / POLAR_FADE_STEPS;
		ring = [];
		for (lon = -180; lon <= 180; lon += 45) ring.push([ lon, lat1 ]);
		for (lon = 180; lon >= -180; lon -= 45) ring.push([ lon, lat0 ]);
		ring.push(ring[0]);
		feats.push({ type: 'Feature', properties: { a: Math.round(a * a * (3 - 2 * a) * 1000) / 1000 },
		             geometry: { type: 'Polygon', coordinates: [ ring ] } });
	}
	return { type: 'FeatureCollection', features: feats };
}

/* The same at the photo's left and right edge (180 degrees), for a map so wide
   that sea shows past them (seaAtSides): the last degrees fading into the sea,
   whatever ends there - no line, and no land cut off sharply. */
var SIDE_FADE = 5, SIDE_FADE_STEPS = 16;

function sideFade() {
	var feats = [], i, a, x0, x1;
	function strip(w, e) {
		feats.push({ type: 'Feature', properties: { a: Math.round(a * a * (3 - 2 * a) * 1000) / 1000 },
		             geometry: { type: 'Polygon', coordinates: [ [ [ w, -85.0511 ], [ e, -85.0511 ], [ e, 85.0511 ], [ w, 85.0511 ], [ w, -85.0511 ] ] ] } });
	}
	for (i = 0; i < SIDE_FADE_STEPS; i++) {
		x0 = Math.round((180 - SIDE_FADE * i / SIDE_FADE_STEPS) * 1e5) / 1e5;
		x1 = Math.round((180 - SIDE_FADE * (i + 1) / SIDE_FADE_STEPS) * 1e5) / 1e5;
		a = 1 - (i + 0.5) / SIDE_FADE_STEPS;
		strip(-x0, -x1);
		strip(x1, x0);
	}
	return { type: 'FeatureCollection', features: feats };
}

/* the dark rim of the names on the photos */
var PHOTO_RIM = { color: 'rgba(0,0,0,0.95)', width: 2.2, blur: 0.6 };

/* satellite photos, with country borders and place names from the vector style on top */
function satelliteStyle(base) {
	var s = {
		version: 8,
		sources: { satellite: JSON.parse(JSON.stringify(SATELLITE_SOURCE)),
		           'satellite-hd': JSON.parse(JSON.stringify(SATELLITE_HD_SOURCE)),
		           'lf-polar': { type: 'geojson', data: polarFade() },
		           'lf-sides': { type: 'geojson', data: sideFade() } },
		layers: [ { id: 'satellite', type: 'raster', source: 'satellite', maxzoom: SATELLITE_HD_FROM + 1 },
		          { id: 'satellite-hd', type: 'raster', source: 'satellite-hd', minzoom: SATELLITE_HD_FROM,
		            paint: { 'raster-opacity': [ 'interpolate', [ 'linear' ], [ 'zoom' ], SATELLITE_HD_FROM, 0, SATELLITE_HD_FROM + 1, 1 ],
		                     'raster-fade-duration': 150 } },
		          { id: 'lf-polar-fade', type: 'fill', source: 'lf-polar', maxzoom: SATELLITE_HD_FROM,
		            paint: { 'fill-color': THEMES.satellite.sea, 'fill-opacity': [ 'get', 'a' ], 'fill-antialias': false } },
		          { id: 'lf-side-fade', type: 'fill', source: 'lf-sides', maxzoom: SATELLITE_HD_FROM, layout: { visibility: 'none' },
		            paint: { 'fill-color': THEMES.satellite.sea, 'fill-opacity': [ 'get', 'a' ], 'fill-antialias': false } } ]
	};
	if (!base)
		return s;
	if (base.glyphs) s.glyphs = base.glyphs;   /* a key set to undefined makes MapLibre reject the whole style */
	if (base.sprite) s.sprite = base.sprite;
	Object.keys(base.sources || {}).forEach(function(k) { s.sources[k] = JSON.parse(JSON.stringify(base.sources[k])); });
	/* names over a photo - bright desert, snow, city roofs: all in the country
	   names' bold type with a strong dark rim (thin letters got lost) */
	var bold = null;
	(base.layers || []).forEach(function(l) {
		if (!bold && l.type === 'symbol' && boldType(l))
			bold = l.layout['text-font'];
	});
	(base.layers || []).forEach(function(l) {
		var id = String(l.id).toLowerCase(), c;
		var isBorder = l.type === 'line' && /boundary|admin|border/.test(id);
		/* ("poi" as a word: the seas' own layer is water_name_point_label) */
		var isLabel = l.type === 'symbol' && (l['source-layer'] === 'place' || l['source-layer'] === 'waterway' ||
			(/place|country|state|city|town|capital|continent|water_name|marine|ocean/.test(id) && !/road|highway|street|transport|(^|[^a-z])poi([^a-z]|$)/.test(id)));
		if (!isBorder && !isLabel)
			return;
		c = JSON.parse(JSON.stringify(l));
		c.paint = c.paint || {};
		if (isBorder) {
			c.paint['line-color'] = '#ffffff';
			c.paint['line-opacity'] = 0.55;
		}
		else {
			c.paint['text-color'] = /water|marine|ocean/.test(id) ? '#bcd6ff' : '#ffffff';
			c.paint['text-halo-color'] = PHOTO_RIM.color;
			c.paint['text-halo-width'] = PHOTO_RIM.width;
			c.paint['text-halo-blur'] = PHOTO_RIM.blur;
			if (c.layout) {
				delete c.layout['icon-image'];
				if (bold && c.layout['text-field']) c.layout['text-font'] = JSON.parse(JSON.stringify(bold));
			}
		}
		s.layers.push(c);
	});
	return s;
}

var STYLE_CSS = [
	'.lf-app{background:var(--lf-bg);color:var(--lf-text);border:1px solid var(--lf-border);border-radius:10px;padding:12px;font-size:14px;line-height:1.4}',
	'.lf-app *{box-sizing:border-box}',
	/* a wide screen in a theme that keeps the page in a narrow column: the map page
	   takes the free room next to it too (fitWide measures it) */
	'.lf-app:not(.lf-full){margin-left:calc(-1*var(--lf-wide-l,0px));margin-right:calc(-1*var(--lf-wide-r,0px))}',
	/* OpenWrt's own theme (and GL.iNet's) keeps every page in a column: on a wide screen
	   this one takes the whole window, its tabs, title and buttons too - as on the other
	   firmwares */
	'@media (min-width:961px){#maincontent.container{max-width:none;padding-left:12px;padding-right:12px;box-sizing:border-box}}',
	/* windows with a row for each device: wider than the theme's, where there is room */
	'#modal_overlay .modal.lf-modal-wide{max-width:min(820px,calc(100vw - 24px))}',
	'.lf-devrow{display:flex;gap:.6em;align-items:center;flex-wrap:wrap;margin:.45em 0 0}',
	'.lf-devrow .lf-devname{flex:1 1 12em;min-width:0;overflow-wrap:anywhere}',
	'.lf-devrow>select{flex:0 0 auto;width:auto!important;max-width:100%}',
	'.lf-devrow>button{flex:0 0 auto}',
	'.lf-devports{font-size:90%;opacity:.8;margin:.15em 0 .5em;overflow-wrap:anywhere}',
	'.lf-ports-area{display:block;width:100%;box-sizing:border-box;min-height:2.4em;resize:vertical;font:inherit;line-height:1.45;overflow-wrap:anywhere}',
	'.lf-bar{display:flex;flex-wrap:wrap;gap:8px;align-items:center}',
	'.lf-spacer{flex:1}',
	'.lf-savebar{display:none;gap:6px;align-items:center}',
	'.lf-app.lf-full .lf-savebar{display:inline-flex;flex-wrap:wrap}',
	'body.lf-fullpage #modal_overlay{z-index:3000!important}',
	'.lf-pagelist{position:fixed;z-index:2147483000;overflow-y:auto;overscroll-behavior:contain;box-sizing:border-box;margin:0;padding:4px 0;border:1px solid rgba(127,127,127,.45);border-radius:6px;box-shadow:0 8px 28px rgba(0,0,0,.35);line-height:1.35;text-align:left;cursor:default;-webkit-user-select:none;user-select:none}',
	'.lf-pl-head{padding:7px 12px 3px;font-size:.8em;font-weight:700;letter-spacing:.03em;opacity:.75;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}',
	'.lf-pl-opt{position:relative;padding:5px 12px 5px 26px;cursor:pointer;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}',
	'.lf-pl-opt.lf-pl-on{background:rgba(127,127,127,.25)}',
	'.lf-pl-opt[aria-selected="true"]{font-weight:600}',
	'.lf-pl-opt[aria-selected="true"]::before{content:"\\2713";position:absolute;left:9px}',
	'.lf-pl-off{opacity:.45;cursor:default}',
	'body.lf-fullpage #maincontent>.alert-message,body.lf-fullpage #lf-notices{position:fixed;top:10px;left:50%;transform:translateX(-50%);z-index:3500;width:min(560px,calc(100% - 24px));margin:0}',
	'.lf-homepop .lf-homedel{margin-top:6px}',
	'.lf-app .lf-btn{background:var(--lf-btn);color:var(--lf-text);border:1px solid var(--lf-border);border-radius:6px;padding:6px 12px;font:inherit;line-height:1.2;cursor:pointer;margin:0;height:auto;min-width:0;text-shadow:none;box-shadow:none}',
	'.lf-app .lf-btn:hover:not(:disabled){border-color:var(--lf-accent)!important;background:var(--lf-hover);color:var(--lf-text)}',
	'.lf-app .lf-btn.lf-on,.lf-app .lf-btn.lf-primary,.lf-app .lf-btn.lf-on:hover:not(:disabled),.lf-app .lf-btn.lf-primary:hover:not(:disabled){background:var(--lf-accent);color:var(--lf-accent-text);border-color:var(--lf-accent)}',
	'.lf-app .lf-btn:disabled{opacity:.45;cursor:default}',
	'.lf-app .lf-btn.lf-sm{padding:3px 8px;font-size:12px}',
	'.lf-app .lf-select,.lf-app .lf-input{background:var(--lf-btn);color:var(--lf-text);border:1px solid var(--lf-border);border-radius:6px;padding:5px 8px;font:inherit;height:auto;margin:0;width:auto;min-width:0;box-shadow:none}',
	'.lf-notice{margin:8px 0;min-height:1.3em;color:var(--lf-muted)}',
	'.lf-notice strong{color:var(--lf-text)}',
	/* warnings and errors: in the page in the style's colours; in a window, which is
	   light or dark with the router's own pages, mixed with its text colour */
	'.lf-warn{color:#b86a00;color:color-mix(in srgb,#f08c00 52%,currentColor)}.lf-app .lf-warn{color:var(--lf-warn,#f59e0b)}',
	'.lf-app .lf-link{color:var(--lf-link,var(--lf-accent));text-decoration:underline;cursor:pointer}',
	'.lf-app .lf-input::placeholder{color:var(--lf-muted);opacity:1}',
	'.lf-debug-text{display:block;width:100%;box-sizing:border-box;max-height:40vh;margin:0 0 10px;font:12px/1.4 ui-monospace,Menlo,Consolas,monospace;white-space:pre;overflow:auto;resize:vertical}',
	'.lf-debug-state{margin:8px 0 6px}',
	'.lf-servers-list{max-height:45vh;overflow:auto;margin:6px 0 8px}',
	'.lf-servers-game,.lf-builtin-game{margin:0 0 6px;padding:6px 8px;border:1px solid rgba(128,128,128,.35);border-radius:6px}',
	'.lf-servers-game summary,.lf-builtin-game summary{cursor:pointer}',
	'.lf-servers-builtin{max-height:35vh;overflow:auto;margin:6px 0 8px}',
	'.lf-servers-builtin .lf-muted{opacity:.75}',
	'.lf-servers-builtin h5{margin:.2em 0}',
	'.lf-servers-table{width:100%;border-collapse:collapse;margin:6px 0 2px;font-size:12px}',
	'.lf-servers-table th,.lf-servers-table td{text-align:left;padding:2px 8px 2px 0;border-bottom:1px solid rgba(128,128,128,.2)}',
	'.lf-servers-table tr.lf-imp td{opacity:.75}',
	'.lf-mono{font-family:ui-monospace,Menlo,Consolas,monospace}',
	'.lf-servers-list .lf-muted{opacity:.75}',
	'.lf-bad{color:#d33a3a;color:color-mix(in srgb,#e02424 60%,currentColor)}.lf-app .lf-bad{color:var(--lf-bad,#ff6b6b)}',
	/* the panel: wide enough for its rows (the server-test setting on one line,
	   the status buttons in one row) with a scrollbar too - the scrollbar's room
	   is kept, so the rows don't move when the panel starts or stops scrolling */
	'.lf-body{display:grid;grid-template-columns:minmax(0,1fr) clamp(360px,36%,460px);gap:12px}',
	/* the panel's content: the status, lag simulator and region, then the servers
	   (whose list reaches down to the panel's bottom). A panel that wide (below the
	   map on a tablet) shows the two side by side. (A layout of its own inside the
	   panel: the panel itself, the size container, never changes how it lays out -
	   Chrome then left the servers out until something else changed) */
	'.lf-pcols{display:flex;flex-direction:column;flex:1 0 auto}',
	'.lf-pservers{display:flex;flex-direction:column;flex:1 0 auto}',
	'@container (min-width:' + PANEL_TWO + 'px){.lf-pcols{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1fr)}.lf-pinfo{border-right:1px solid var(--lf-border)}}',
	/* a wide panel: its small print a size up, easier to read */
	'.lf-panel{container-type:inline-size}',
	'@container (min-width:430px){.lf-panel>*{font-size:15px}.lf-panel .lf-sm,.lf-panel .lf-switch,.lf-panel .lf-btn.lf-sm,.lf-panel .lf-servers-table,.lf-panel .lf-search .lf-select,.lf-panel .lf-crow .lf-input{font-size:13px}' +
		'.lf-panel .lf-sec h4{font-size:12px}.lf-panel .lf-tab{font-size:14px}}',
	'@media (max-width:960px){.lf-body{grid-template-columns:minmax(0,1fr)}.lf-panel{height:auto!important}}',
	'.lf-mapwrap{position:relative;height:var(--lf-maph,72vh);min-height:440px;border-radius:8px;overflow:hidden;border:1px solid var(--lf-border);background:var(--lf-sea,var(--lf-panel))}',
	'.lf-app.lf-globe .lf-mapwrap{background:var(--lf-space,var(--lf-panel))}',
	'.lf-panel{display:flex;flex-direction:column;height:var(--lf-maph,72vh);min-height:440px;scrollbar-gutter:stable;background:var(--lf-panel);border:1px solid var(--lf-border);border-radius:8px;overflow-x:hidden;overflow-y:auto;overscroll-behavior:contain;scrollbar-width:thin;scrollbar-color:var(--lf-border) transparent}',
	'@media (max-width:700px){.lf-mapwrap{height:60vh;min-height:300px}}',
	/* (--lf-maph: the height the rest of the page leaves - fitTall; on ASUS routers the page around the map's frame sets it) */
	/* stacked layout (map above, panel below): the panel is part of the page, not a box
	   that scrolls on its own - one that is even a pixel taller than its content would
	   keep the finger (overscroll contain) and the page would stop scrolling there */
	'@media (max-width:960px){.lf-app .lf-panel{overflow:visible;overflow-x:clip;overscroll-behavior:auto}.lf-app.lf-full .lf-panel{overflow-x:hidden;overflow-y:auto;overscroll-behavior:contain}}',
	/* the whole panel scrolls, so every section stays reachable however many are open */
	'.lf-panel>*{flex-shrink:0}',
	'.lf-panel::-webkit-scrollbar{width:8px}',
	'.lf-panel::-webkit-scrollbar-thumb{background:var(--lf-border);border-radius:4px}',
	'.lf-sec{padding:10px 12px;border-bottom:1px solid var(--lf-border)}',
	'.lf-sec h4{margin:0 0 6px;font-size:11px;letter-spacing:.08em;text-transform:uppercase;color:var(--lf-muted);font-weight:600;display:flex;align-items:center;gap:6px}',
	'.lf-line{display:flex;align-items:center;gap:6px;margin:3px 0;flex-wrap:wrap}',
	/* the tools at the end of the status part: they fill their row. Under them, across the
	   whole width, Share ports… in the theme's own colour (a browser without color-mix
	   shows it as a button like the others) */
	'.lf-app .lf-tools>.lf-btn{flex:1 1 auto;text-align:center}',
	'.lf-app .lf-tools>.lf-shareportsbtn{flex:1 0 100%;grid-column:1/-1;box-sizing:border-box;display:flex;align-items:center;justify-content:center;gap:7px;margin-top:2px;padding:6px 10px;font-weight:600;border-color:color-mix(in srgb,var(--lf-accent) 55%,var(--lf-btn));background:color-mix(in srgb,var(--lf-accent) 16%,var(--lf-btn));transition:background .15s,border-color .15s}',
	'.lf-app .lf-tools>.lf-shareportsbtn:hover:not(:disabled){border-color:var(--lf-accent);background:color-mix(in srgb,var(--lf-accent) 28%,var(--lf-btn))}',
	'.lf-shareicon{flex:none;display:inline-flex;color:var(--lf-link,var(--lf-accent))}',
	'.lf-shareicon svg{display:block;width:1.2em;height:1.2em}',
	'.lf-dot{display:inline-block;width:9px;height:9px;border-radius:50%;flex:none}',
	'.lf-status{display:flex;align-items:flex-start;gap:6px;margin:4px 0}',
	'.lf-status .lf-dot{margin-top:.42em}',
	'.lf-status-text{flex:1;min-width:0}',
	'.lf-muted{color:var(--lf-muted)}',
	'.lf-sm{font-size:12px}',
	'.lf-app .lf-units .lf-btn{min-width:38px;padding:4px 9px;font-size:12px;line-height:1.3}',
	'.lf-app .lf-units .lf-btn:focus-visible{outline:2px solid currentColor;outline-offset:-3px}',
	'.lf-circles{max-height:132px;overflow:auto}',
	'.lf-crow{display:flex;align-items:center;gap:4px;margin:4px 0}',
	/* (each box as wide as its longest value - "-122.4194" - no spin arrows eating into it;
	   the arrow keys still step the number) */
	'.lf-crow .lf-input{flex:0 1 auto;min-width:0;padding:3px 5px;font-size:12px;-moz-appearance:textfield;appearance:textfield}',
	'.lf-crow .lf-input::-webkit-inner-spin-button,.lf-crow .lf-input::-webkit-outer-spin-button{-webkit-appearance:none;margin:0}',
	'.lf-crow .lf-lat{width:calc(8.6ch + 12px)}',
	'.lf-crow .lf-lon{width:calc(9.6ch + 12px)}',
	'.lf-crow .lf-rad{width:calc(5.6ch + 12px)}',
	'.lf-crow .lf-num{min-width:24px;cursor:pointer;color:var(--lf-muted)}',
	'.lf-crow .lf-num:hover{color:var(--lf-text)}',
	'.lf-app .lf-tabs{display:flex;border-bottom:1px solid var(--lf-border)}',
	'.lf-app .lf-tab{flex:1;background:none;border:0;border-bottom:2px solid transparent;color:var(--lf-muted);padding:8px 4px;font:inherit;font-size:13px;cursor:pointer;display:flex;gap:5px;align-items:center;justify-content:center;margin:0}',
	'.lf-app .lf-tab.lf-on{color:var(--lf-text);border-bottom-color:var(--lf-accent)}',
	'.lf-search{padding:8px 12px;border-bottom:1px solid var(--lf-border)}',
	'.lf-search{display:flex;flex-wrap:wrap;gap:6px}',
	/* the search box never narrower than its "Search IP / country" (it was cut
	   off at the end beside the lists); where the row is too narrow for both,
	   the lists and Clear go together to the next line */
	'.lf-search .lf-input{flex:1 1 calc(9.75em + 20px);min-width:0;width:auto}',
	'.lf-search-opts{display:flex;flex-wrap:wrap;gap:6px;flex:0 1 auto;min-width:0}',
	'.lf-search .lf-select,.lf-search .lf-btn{flex:none}',
	'.lf-app .lf-search .lf-select{font-size:12px;padding:4px 6px}',
	'.lf-list{flex:1 0 auto;min-height:160px}',
	'.lf-row{display:flex;gap:8px;align-items:flex-start;padding:7px 12px;border-bottom:1px solid var(--lf-border);cursor:pointer}',
	'.lf-row:hover{background:var(--lf-hover)}',
	'.lf-row .lf-dot{margin-top:5px}',
	'.lf-row-main{flex:1;min-width:0}',
	'.lf-ip{font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;font-size:12.5px;word-break:break-all}',
	'.lf-empty{padding:16px 12px;color:var(--lf-muted)}',
	'.lf-overlay{position:absolute;inset:0;display:none;align-items:center;justify-content:center;background:rgba(0,0,0,.35);z-index:5;padding:16px}',
	'.lf-card{max-width:420px;background:var(--lf-panel);color:var(--lf-text);border:1px solid var(--lf-border);padding:20px;border-radius:10px;box-shadow:0 8px 32px rgba(0,0,0,.35)}',
	'.lf-card h3{margin:0 0 8px;color:var(--lf-text)}',
	'.lf-message{position:absolute;inset:0;display:flex;align-items:center;justify-content:center;padding:16px;text-align:center;color:var(--lf-muted)}',
	'.lf-app .maplibregl-popup-content{background:var(--lf-panel);color:var(--lf-text);border:1px solid var(--lf-border);font-size:12.5px;padding:11px 12px;border-radius:10px;box-shadow:0 8px 26px rgba(0,0,0,.32)}',
	/* the X: a round button in the theme's colours, its cross drawn (the library's is
	   a small bare "x" character in the corner). Only the heading beside it keeps
	   clear of it, what is below has the whole width */
	'.lf-app .maplibregl-popup-content{--lf-x:24px}',
	'.lf-app .maplibregl-popup-content>div::before{content:"";float:right;width:calc(var(--lf-x) + 4px);height:calc(var(--lf-x) - 6px)}',
	'.lf-app .maplibregl-popup-close-button{top:7px;right:7px;width:var(--lf-x);height:var(--lf-x);padding:0;margin:0;border:1px solid var(--lf-border);border-radius:50%;background:var(--lf-btn);color:var(--lf-muted);font-size:0;line-height:0;cursor:pointer;z-index:1;transition:background-color .12s,color .12s,border-color .12s}',
	'.lf-app .maplibregl-popup-close-button::before,.lf-app .maplibregl-popup-close-button::after{content:"";position:absolute;left:50%;top:50%;width:46%;height:1.75px;border-radius:2px;background:currentColor;transform:translate(-50%,-50%) rotate(45deg)}',
	'.lf-app .maplibregl-popup-close-button::after{transform:translate(-50%,-50%) rotate(-45deg)}',
	'.lf-app .maplibregl-popup-close-button:hover,.lf-app .maplibregl-popup-close-button:active{background:var(--lf-accent);border-color:var(--lf-accent);color:var(--lf-accent-text)}',
	'.lf-app .maplibregl-popup-close-button:focus-visible{outline:2px solid var(--lf-accent);outline-offset:2px}',
	'.lf-app .maplibregl-popup-anchor-bottom .maplibregl-popup-tip,.lf-app .maplibregl-popup-anchor-bottom-left .maplibregl-popup-tip,.lf-app .maplibregl-popup-anchor-bottom-right .maplibregl-popup-tip{border-top-color:var(--lf-panel)}',
	'.lf-app .maplibregl-popup-anchor-top .maplibregl-popup-tip,.lf-app .maplibregl-popup-anchor-top-left .maplibregl-popup-tip,.lf-app .maplibregl-popup-anchor-top-right .maplibregl-popup-tip{border-bottom-color:var(--lf-panel)}',
	'.lf-app .maplibregl-popup-anchor-left .maplibregl-popup-tip{border-right-color:var(--lf-panel)}',
	'.lf-app .maplibregl-popup-anchor-right .maplibregl-popup-tip{border-left-color:var(--lf-panel)}',
	'.lf-dark .maplibregl-ctrl-group{background:var(--lf-btn);box-shadow:0 0 0 1px var(--lf-border)}',
	'.lf-dark .maplibregl-ctrl-group button+button{border-top-color:var(--lf-border)}',
	'.lf-dark .maplibregl-ctrl button .maplibregl-ctrl-icon{filter:invert(1)}',
	'.lf-app.lf-dark .maplibregl-ctrl-attrib.maplibregl-ctrl{background-color:var(--lf-panel);color:var(--lf-muted)}',
	'.lf-app.lf-dark .maplibregl-ctrl-attrib a{color:var(--lf-text)}',
	'.lf-dark .maplibregl-ctrl-attrib-button{filter:invert(1)}',
	/* The themes' moving parts only ever move (transform) or fade (opacity) - the
	   graphics card shifts layers it already has, nothing is drawn again frame
	   after frame; no blending modes or filters over the map (each costs a pass
	   over the whole map on every frame). And they change 20 times a second, all
	   at the same moments (steps() of a twentieth of a second, from the same
	   start): not on every frame of the screen - 60 to 144 a second - for
	   moves of a fraction of a pixel. A layer reaches out only on the side it
	   moves in. */
	'.lf-fx{position:absolute;inset:0;z-index:1;pointer-events:none;overflow:hidden}',
	'.lf-fx-stars{position:absolute;left:0;bottom:0;top:-512px;right:-512px;background-size:512px 512px;opacity:.75;will-change:transform,opacity}',
	'.lf-fx-far{animation:lf-stars-a 180s steps(3600) infinite,lf-twinkle 7s steps(140) infinite alternate}',
	'.lf-fx-near{top:-384px;right:-384px;animation:lf-stars-b 44s steps(880) infinite,lf-twinkle 2.6s steps(52) infinite alternate}',
	'@keyframes lf-stars-a{from{transform:translate(0,0)}to{transform:translate(-512px,512px)}}',
	'@keyframes lf-stars-b{from{transform:translate(0,0)}to{transform:translate(-384px,384px)}}',
	'@keyframes lf-twinkle{from{opacity:.25}to{opacity:1}}',
	'.lf-shoot{position:absolute;width:130px;height:2px;border-radius:2px;opacity:0;background:linear-gradient(90deg,rgba(255,255,255,0),#fff);box-shadow:0 0 6px #c7d2fe;transform:rotate(-28deg);animation:lf-shoot linear infinite}',
	'@keyframes lf-shoot{0%{opacity:0;transform:rotate(-28deg) translateX(0)}2%{opacity:1}9%{opacity:0;transform:rotate(-28deg) translateX(-340px)}100%{opacity:0;transform:rotate(-28deg) translateX(-340px)}}',
	/* (the second cloud drifts its own way - after .lf-fx-nebula below, which would win otherwise) */
	'.lf-fx-nebula.lf-fx-nebula2{animation:lf-drift2 24s steps(480) infinite alternate;opacity:.32}',
	'@keyframes lf-drift2{from{transform:translate(4%,-3%) rotate(0)}to{transform:translate(-4%,3%) rotate(8deg)}}',
	'.lf-fx-nebula{position:absolute;inset:-10%;opacity:.45;will-change:transform;animation:lf-drift 18s steps(360) infinite alternate;background:' +
		'radial-gradient(ellipse 40% 30% at 20% 30%,rgba(139,92,246,.45),transparent 70%),' +
		'radial-gradient(ellipse 35% 25% at 75% 65%,rgba(236,72,153,.30),transparent 70%),' +
		'radial-gradient(ellipse 30% 40% at 60% 20%,rgba(56,189,248,.25),transparent 70%)}',
	'@keyframes lf-drift{from{transform:translate(0,0) scale(1)}to{transform:translate(-5%,3%) scale(1.15)}}',
	/* (the effects lie over the map's names: faint enough that every name shows through) */
	/* Cyberpunk: a skyline on the horizon (its windows' lights going off and on at random), a neon grid floor rolling towards the horizon (one layer tilted
	   once, then only moved along), neon rain in two layers, faint scan lines, a
	   scan band, glitch bars that flash now and then, a HUD frame and prompt */
	'.lf-fx-cy-skyline{position:absolute;left:0;right:0;bottom:30%;height:76px;background-size:auto 76px;background-repeat:repeat-x;background-position:50% 100%;opacity:.2}',
	'.lf-fx-cy-win{opacity:.62;animation:lf-cy-lights steps(1) infinite}',
	'.lf-fx-cy-win1{animation-duration:7.3s}.lf-fx-cy-win2{animation-duration:9.1s;animation-delay:-3.2s}.lf-fx-cy-win3{animation-duration:11.7s;animation-delay:-7.9s}',
	'.lf-fx-cy-win4{animation-duration:6.1s;animation-delay:-1.4s}.lf-fx-cy-win5{animation-duration:13.9s;animation-delay:-5.5s}.lf-fx-cy-win6{animation:none}',
	'@keyframes lf-cy-lights{0%{opacity:.62}31%{opacity:0}47%{opacity:.62}68%{opacity:.62}72%{opacity:0}79%{opacity:.62}}',
	'.lf-fx-cy-horizon{position:absolute;left:0;right:0;bottom:30%;height:2px;margin-bottom:-1px;background:linear-gradient(90deg,transparent,#ff2bd6 20%,#00f0ff 50%,#ff2bd6 80%,transparent);box-shadow:0 0 12px 2px rgba(255,43,214,.45);opacity:.6}',
	'.lf-fx-cy-floor{position:absolute;left:-60%;right:-60%;bottom:0;height:30%;perspective:260px;perspective-origin:50% 0;overflow:hidden;opacity:.32}',
	'.lf-fx-cy-grid{position:absolute;left:0;right:0;top:0;height:300%;transform-origin:50% 0;will-change:transform;' +
		'background-image:linear-gradient(rgba(255,43,214,.8) 2px,transparent 2px),linear-gradient(90deg,rgba(0,240,255,.55) 2px,transparent 2px);background-size:56px 56px;' +
		'animation:lf-cy-floor 2.8s steps(56) infinite}',
	'@keyframes lf-cy-floor{from{transform:rotateX(72deg) translateY(-56px)}to{transform:rotateX(72deg) translateY(0)}}',
	'.lf-fx-cy-rain{position:absolute;left:0;right:0;top:-512px;bottom:0;background-size:512px 512px;will-change:transform}',
	'.lf-fx-cy-rain1{animation:lf-cy-rain1 3.2s steps(64) infinite;opacity:.45}',
	'.lf-fx-cy-rain2{top:-384px;animation:lf-cy-rain2 1.8s steps(36) infinite;opacity:.6}',
	'@keyframes lf-cy-rain1{from{transform:translateY(0)}to{transform:translateY(512px)}}',
	'@keyframes lf-cy-rain2{from{transform:translateY(0)}to{transform:translateY(384px)}}',
	'.lf-fx-cy-lines{position:absolute;inset:0;background:repeating-linear-gradient(0deg,rgba(0,0,0,.16) 0 1px,transparent 1px 3px)}',   /* (still) */
	'.lf-fx-cy-sweep{position:absolute;left:0;right:0;top:0;height:16%;background:linear-gradient(transparent,rgba(0,240,255,.07) 70%,rgba(0,240,255,.16) 96%,transparent);will-change:transform;animation:lf-roll 6s steps(120) infinite}',
	'.lf-fx-cy-glitch i{position:absolute;left:0;right:0;height:3px;opacity:0;animation:lf-cy-glitch steps(1) infinite}',
	'.lf-fx-cy-glitch i:nth-child(1){top:23%;background:rgba(255,43,214,.55);animation-duration:7.3s}',
	'.lf-fx-cy-glitch i:nth-child(2){top:58%;height:6px;left:12%;right:30%;background:rgba(0,240,255,.45);animation-duration:11.1s;animation-delay:-4s}',
	'.lf-fx-cy-glitch i:nth-child(3){top:81%;height:2px;left:40%;background:rgba(255,255,255,.5);animation-duration:5.7s;animation-delay:-2s}',
	'@keyframes lf-cy-glitch{0%{opacity:0}90%{opacity:1}91%{opacity:0}94%{opacity:.8}95%{opacity:0}100%{opacity:0}}',
	'.lf-fx-cy-frame{position:absolute;inset:0;box-shadow:inset 0 0 0 1px rgba(0,240,255,.28),inset 0 0 70px 12px rgba(120,20,190,.28)}',
	'.lf-fx-cy-c{position:absolute;width:28px;height:28px;border:2px solid #00f0ff;box-shadow:0 0 8px rgba(0,240,255,.6)}',
	'.lf-fx-cy-tl{left:10px;top:10px;border-right:0;border-bottom:0}.lf-fx-cy-tr{right:10px;top:10px;border-left:0;border-bottom:0;border-color:#ff2bd6;box-shadow:0 0 8px rgba(255,43,214,.6)}',
	'.lf-fx-cy-bl{left:10px;bottom:10px;border-right:0;border-top:0;border-color:#ff2bd6;box-shadow:0 0 8px rgba(255,43,214,.6)}.lf-fx-cy-br{right:10px;bottom:28px;border-left:0;border-top:0}',
	'.lf-fx-cy-hud{position:absolute;left:46px;bottom:16px;font:600 12px/1.2 ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;letter-spacing:.14em;color:#7df9ff;text-shadow:0 0 6px rgba(0,240,255,.8),0 0 14px rgba(255,43,214,.45);padding:4px 7px;margin:-4px -7px;border-radius:4px;background:rgba(5,3,12,.93)}',
	'.lf-fx-cy-hud b{color:#ff2bd6;font-weight:400}',
	'.lf-fx-cy-hud .lf-fx-cy-cursor{background:#ff2bd6;box-shadow:0 0 6px rgba(255,43,214,.9)}',
	/* Storm: two cloud layers drifting, slanting rain, a lightning flash with its bolt now and then, darker edges */
	'.lf-fx-st-clouds{position:absolute;left:0;top:0;bottom:0;right:-1200px;background-size:1200px 800px;background-repeat:repeat-x;will-change:transform}',
	'.lf-fx-st-c1{animation:lf-st-drift1 90s steps(1800) infinite;opacity:.19}',
	'.lf-fx-st-c2{top:-200px;animation:lf-st-drift2 55s steps(1100) infinite;opacity:.13}',
	'@keyframes lf-st-drift1{from{transform:translateX(0)}to{transform:translateX(-1200px)}}',
	'@keyframes lf-st-drift2{from{transform:translateX(0)}to{transform:translateX(-1200px)}}',
	'.lf-fx-st-slant{position:absolute;left:-20%;right:-20%;top:-20%;bottom:-20%;transform:rotate(14deg)}',
	'.lf-fx-st-rain{position:absolute;left:0;right:0;top:-512px;bottom:0;background-size:512px 512px;will-change:transform;animation:lf-st-rain 1.4s steps(28) infinite;opacity:.5}',
	'@keyframes lf-st-rain{from{transform:translateY(0)}to{transform:translateY(512px)}}',
	'.lf-fx-st-flash{position:absolute;inset:0;background:#dbe8ff;opacity:0;animation:lf-st-flash 13s steps(1) infinite}',
	'@keyframes lf-st-flash{0%{opacity:0}86%{opacity:0}86.5%{opacity:.16}87%{opacity:0}88%{opacity:.22}88.5%{opacity:0}100%{opacity:0}}',
	'.lf-fx-st-bolt{position:absolute;left:62%;top:0;width:90px;height:225px;background-size:100% 100%;opacity:0;animation:lf-st-bolt 13s steps(1) infinite}',
	'@keyframes lf-st-bolt{0%{opacity:0}88%{opacity:0}88.5%{opacity:.85}89.5%{opacity:0}100%{opacity:0}}',
	'.lf-fx-st-dark{position:absolute;inset:0;box-shadow:inset 0 0 60px 9px rgba(0,0,0,.42)}',
	/* Retro arcade: pixel stars (one layer blinking), the drone to shoot (arcadeGame), a pixel grid, the score, the screen's dark curve */
	'.lf-fx-ar-stars{position:absolute;inset:0;background-size:512px 512px;opacity:.7}',
	'.lf-fx-ar-blink{animation:lf-blink 1.4s steps(1) infinite}',
	/* (the drone is the only thing in the effects that catches clicks) */
	'.lf-fx-ar-drone{position:absolute;left:0;top:20%;width:52px;height:36px;padding:6px;margin:-6px;box-sizing:content-box;pointer-events:auto;cursor:crosshair;will-change:transform;animation:lf-ar-fly 8s steps(160) infinite}',
	'.lf-fx-ar-drone.lf-hit,.lf-fx-ar-drone.lf-behind{opacity:0;pointer-events:none}',
	'.lf-fx-ar-drone.lf-orbit{top:0!important;animation:none!important}',
	'.lf-fx-ar-bob{position:absolute;left:6px;top:6px;width:52px;height:36px;background-size:100% 100%;animation:lf-ar-bob .8s steps(16) infinite alternate}',
	'@keyframes lf-ar-bob{from{transform:translateY(-3px)}to{transform:translateY(3px)}}',
	'@keyframes lf-ar-fly{from{transform:translateX(-90px)}to{transform:translateX(calc(100vw + 40px))}}',
	'.lf-fx-ar-boom{position:absolute;width:78px;height:66px;margin:-33px 0 0 -39px;background-size:100% 100%;animation:lf-ar-boom .6s steps(12) forwards}',
	'@keyframes lf-ar-boom{from{transform:scale(.4);opacity:1}to{transform:scale(1.6);opacity:0}}',
	'.lf-fx-ar-pts{position:absolute;font:700 15px/1 ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;color:#ffd400;text-shadow:2px 2px 0 #000;white-space:nowrap;animation:lf-ar-pts .9s steps(18) forwards}',
	'@keyframes lf-ar-pts{from{transform:translate(-50%,-50%);opacity:1}to{transform:translate(-50%,-260%);opacity:0}}',
		'.lf-fx-ar-pixels{position:absolute;inset:0;background:repeating-linear-gradient(0deg,rgba(0,0,0,.22) 0 1px,transparent 1px 3px),repeating-linear-gradient(90deg,rgba(0,0,0,.12) 0 1px,transparent 1px 3px)}',
	'.lf-fx-ar-hud{position:absolute;z-index:1;left:52px;right:16px;top:12px;display:flex;justify-content:flex-start;gap:0;font:700 13px/1 ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;letter-spacing:.12em;color:#ff2d55;text-shadow:2px 2px 0 #000}',
	'.lf-fx-ar-hud>*{padding:3px 5px;margin:-3px -5px;border-radius:3px;background:rgba(6,6,15,.92)}',
	'.lf-fx-ar-hi{position:absolute;left:calc((100% - var(--lf-padr,0px)) / 2 - 18px);transform:translateX(-50%);color:#ffd400;white-space:nowrap}',
	'.lf-fx-ar-coin{position:absolute;z-index:1;left:calc((100% - var(--lf-padr,0px)) / 2);bottom:30px;transform:translateX(-50%);white-space:nowrap;padding:5px 6px 5px 10px;border-radius:4px;background:rgba(6,6,15,.92);font:700 16px/1 ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;letter-spacing:.3em;color:#ffd400;text-shadow:2px 2px 0 #000;animation:lf-blink 1.2s steps(1) infinite}',
	'.lf-fx-ar-crt{position:absolute;inset:0;border-radius:16px;box-shadow:inset 0 0 0 2px rgba(91,91,255,.25),inset 0 0 56px 8px rgba(0,0,0,.55)}',
	/* Treasure map: paper grain, rhumb lines out of a compass rose, burnt edges */
	'.lf-fx-paper{position:absolute;inset:0;mix-blend-mode:multiply;opacity:.35}',   /* (still: drawn once) */
	'.lf-fx-rhumb{position:absolute;left:-1404px;bottom:-1404px;width:3000px;height:3000px;opacity:.3}',
	'.lf-fx-compass{position:absolute;left:16px;bottom:16px;width:160px;height:160px;background-size:100% 100%;opacity:.9;filter:drop-shadow(0 1px 1px rgba(90,58,26,.35))}',
	'.lf-fx-vignette{position:absolute;inset:0;box-shadow:inset 0 0 56px 10px rgba(110,70,25,.42),inset 0 0 12px 3px rgba(70,40,10,.48)}',
	'@media (max-width:600px){.lf-fx-compass{width:76px;height:76px;left:10px;bottom:10px;opacity:.8}.lf-fx-rhumb{left:-1452px;bottom:-1452px}}',
	/* Winter holidays: two layers of snow falling, lights along the top, frost in the corners */
	'.lf-fx-sway{position:absolute;inset:0;will-change:transform}',
	'.lf-fx-sway1{animation:lf-sway 9s steps(180) infinite alternate}',
	'.lf-fx-sway2{animation:lf-sway 6s steps(120) infinite alternate-reverse}',
	'@keyframes lf-sway{from{transform:translateX(-24px)}to{transform:translateX(24px)}}',
	'.lf-fx-snow{position:absolute;left:-24px;right:-24px;top:-512px;bottom:0;background-size:512px 512px;will-change:transform}',
	'.lf-fx-snow1{animation:lf-snow1 26s steps(520) infinite;opacity:.7}',
	'.lf-fx-snow2{top:-384px;animation:lf-snow2 14s steps(280) infinite;opacity:.85}',
	'@keyframes lf-snow1{from{transform:translateY(0)}to{transform:translateY(512px)}}',
	'@keyframes lf-snow2{from{transform:translateY(0)}to{transform:translateY(384px)}}',
	'.lf-fx-lights{position:absolute;left:0;right:0;top:0;height:34px;background-repeat:repeat-x;background-size:240px 34px}',
	'.lf-fx-lights1{animation:lf-blink 1.6s steps(1) infinite}',
	'.lf-fx-lights2{animation:lf-blink 1.6s steps(1) infinite reverse}',
	'@keyframes lf-blink{0%{opacity:1}50%{opacity:0}}',
	'.lf-fx-frost{position:absolute;inset:0;background:radial-gradient(ellipse 30% 35% at 0 100%,rgba(220,235,255,.18),transparent 70%),' +
		'radial-gradient(ellipse 30% 35% at 100% 100%,rgba(220,235,255,.18),transparent 70%);box-shadow:inset 0 0 60px 10px rgba(180,210,255,.12)}',
	/* Terminal: scan lines, a refresh band rolling down, a flicker, the tube's dark curved edge, a prompt */
	'.lf-fx-crt{position:absolute;inset:0;background:repeating-linear-gradient(0deg,rgba(0,0,0,.28) 0 1px,transparent 1px 3px);animation:lf-flicker 4s steps(1) infinite}',
	'@keyframes lf-flicker{0%{opacity:.9}3%{opacity:.75}6%{opacity:.9}50%{opacity:.85}53%{opacity:.95}100%{opacity:.9}}',
	'.lf-fx-refresh{position:absolute;left:0;right:0;top:0;height:20%;background:linear-gradient(transparent,rgba(51,255,77,.06),transparent);will-change:transform;animation:lf-roll 7s steps(140) infinite}',
	'@keyframes lf-roll{from{transform:translateY(-100%)}to{transform:translateY(550%)}}',
	'.lf-fx-tube{position:absolute;inset:0;border-radius:18px;box-shadow:inset 0 0 0 2px rgba(51,255,77,.18),inset 0 0 60px 9px rgba(0,0,0,.65)}',
	'.lf-fx-prompt{position:absolute;z-index:1;left:18px;bottom:16px;font:13px/1.2 ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;color:#5cff6b;text-shadow:0 0 6px rgba(51,255,77,.7);padding:4px 7px;margin:-4px -7px;border-radius:4px;background:rgba(1,6,2,.93)}',
	'.lf-fx-cursor{display:inline-block;width:.6em;height:1.05em;margin-left:.35em;vertical-align:-.15em;background:#5cff6b;box-shadow:0 0 6px rgba(51,255,77,.8);animation:lf-blink 1.1s steps(1) infinite}',
	/* a phone's small map: the dark edges narrower and the decorations smaller, so
	   the names and servers near the sides stay as clear as in the middle */
	'@media (max-width:700px){' +
		'.lf-fx-st-dark{box-shadow:inset 0 0 34px 4px rgba(0,0,0,.4)}' +
		'.lf-fx-ar-crt{box-shadow:inset 0 0 0 2px rgba(91,91,255,.25),inset 0 0 30px 4px rgba(0,0,0,.5)}' +
		'.lf-fx-tube{box-shadow:inset 0 0 0 2px rgba(51,255,77,.18),inset 0 0 32px 5px rgba(0,0,0,.6)}' +
		'.lf-fx-vignette{box-shadow:inset 0 0 30px 6px rgba(110,70,25,.38),inset 0 0 10px 2px rgba(70,40,10,.45)}' +
		'.lf-fx-cy-frame{box-shadow:inset 0 0 0 1px rgba(0,240,255,.28),inset 0 0 34px 5px rgba(120,20,190,.25)}' +
		'.lf-fx-cy-skyline{height:50px;background-size:auto 50px}' +
		'.lf-fx-cy-c{width:18px;height:18px}.lf-fx-cy-hud{left:36px;font-size:10.5px;letter-spacing:.08em}' +
		'.lf-fx-prompt{font-size:11.5px}' +
		'.lf-fx-ar-hud{left:60px;right:14px;justify-content:space-between;font-size:11.5px;letter-spacing:.05em}' +
		'.lf-fx-ar-hi{position:static;transform:none}' +
		'.lf-fx-ar-coin{font-size:12.5px;letter-spacing:.18em;bottom:22px}' +
	'}',
	/* (canvases over the map: mapCanvas) */
	'.lf-fx-canvas{position:absolute;left:0;top:0;width:100%;height:100%}',
	/* Antarctica: snow blown along */
	'.lf-fx-an-wind{position:absolute;left:-20%;right:-20%;top:-20%;bottom:-20%;transform:rotate(-14deg)}',
	'.lf-fx-an-snow{position:absolute;left:0;right:-512px;top:0;bottom:0;background-size:512px 512px;opacity:.5;will-change:transform;animation:lf-an-snow 17s steps(340) infinite}',
	'@keyframes lf-an-snow{from{transform:translateX(0)}to{transform:translateX(-512px)}}',
	/* Backdrops behind the map (livePaint) */
	'.lf-back{position:absolute;inset:0;overflow:hidden;pointer-events:none}',
	'.lf-bk-live{transition:opacity .6s}',
	'@media (prefers-reduced-motion:reduce){.lf-fx *,.lf-back *{animation:none!important}}',
	'.lf-mapwrap .maplibregl-popup,.lf-mapwrap .maplibregl-marker{z-index:3}',
	'.lf-welcome{max-width:640px;max-height:calc(100% - 24px);overflow:auto}',
	'.lf-welcome h3{margin:0 0 6px}',
	'.lf-welcome p{margin:0 0 10px}',
	'.lf-wcols{display:grid;grid-template-columns:1fr 1fr;gap:16px;margin:4px 0 10px}',
	'@media (max-width:700px){.lf-wcols{grid-template-columns:1fr}}',
	'.lf-welcome h4{margin:0 0 6px;font-size:14px}',
	'.lf-wcan{color:var(--lf-good,#22c55e)}',
	'.lf-wcant{color:var(--lf-bad,#ff6b6b)}',
	'.lf-wlist{list-style:none;margin:0;padding:0;font-size:13px;line-height:1.4}',
	'.lf-wlist li{display:flex;gap:8px;margin:0 0 6px}',
	'.lf-wmark{flex:none;font-weight:bold;width:14px;text-align:center}',
	'.lf-wyes .lf-wmark{color:var(--lf-good,#22c55e)}',
	'.lf-wno .lf-wmark{color:var(--lf-bad,#ff6b6b)}',
	'.lf-wsteps{font-size:13px;color:var(--lf-muted)}',
	'.lf-credit{margin-top:12px;font-size:12px;color:var(--lf-muted);text-align:right;font-style:italic;letter-spacing:.02em}',
	'.lf-sechead{display:flex;flex-wrap:wrap;justify-content:space-between;align-items:baseline;gap:2px 10px;margin:0 0 6px}',
	'.lf-sechead h4{margin:0!important}',
	'.lf-version{font-size:11.5px;color:var(--lf-muted)}',
	'.lf-version .lf-build{color:var(--lf-link,var(--lf-accent));font-weight:700;white-space:nowrap}',
	'.lf-app .lf-sechead .lf-update-check{font-size:12px;padding:3px 8px;line-height:1.5;white-space:normal}',
	'.lf-version a{color:inherit;text-decoration:underline}',
	'.lf-version .lf-newer{color:var(--lf-link,var(--lf-accent));font-weight:600}',
	'.lf-laghead{display:flex;align-items:center;gap:6px;margin-bottom:4px}',
	'.lf-laghead h4{margin:0!important}',
	'.lf-app .lf-laghead .lf-btn{padding:0 7px;line-height:18px;border-radius:50%}',
	'.lf-switch{display:inline-flex;align-items:center;gap:5px;font-size:12px;cursor:pointer;margin:0}',
	'.lf-switch input{margin:0}',
	'.lf-lagrow{display:flex;justify-content:space-between;align-items:center;gap:8px;font-size:12.5px;margin:3px 0}',
	'.lf-lagin{white-space:nowrap;color:var(--lf-muted)}',
	'.lf-laghelp{font-size:12.5px;margin:2px 0 8px;padding:8px 10px;border:1px solid var(--lf-border);border-radius:6px;background:var(--lf-bg)}',
	'.lf-laghelp p{margin:0 0 6px}',
	'.lf-laghelp h4{margin:6px 0 4px!important;font-size:12.5px;text-transform:none;letter-spacing:0}',
	'.lf-laghelp .lf-wlist{font-size:12px}',
	'.lf-app .lf-laghelp h4.lf-wcan{color:var(--lf-good,#22c55e)}',
	'.lf-app .lf-laghelp h4.lf-wcant{color:var(--lf-bad,#ff6b6b)}',
	'.lf-cmd{display:block;margin-top:4px;padding:4px 6px;border-radius:4px;background:var(--lf-bg);border:1px solid var(--lf-border);font-size:11px;word-break:break-all;user-select:all}',
	'.lf-menuwrap{position:relative;display:inline-block}',
	'.lf-menu{position:absolute;top:calc(100% + 4px);left:0;z-index:30;min-width:210px;background:var(--lf-panel);color:var(--lf-text);border:1px solid var(--lf-border);border-radius:8px;padding:6px;box-shadow:0 8px 24px rgba(0,0,0,.35)}',
	'.lf-mitem{display:flex;align-items:center;gap:8px;padding:6px 8px;border-radius:5px;cursor:pointer;white-space:nowrap;margin:0}',
	'.lf-mitem:hover{background:var(--lf-hover)}',
	'.lf-mitem input{margin:0}',
	'.lf-msize{border-bottom:1px solid var(--lf-border);margin-bottom:4px;padding-bottom:4px}.lf-mhead{padding:4px 8px 2px;font-size:12px;color:var(--lf-muted)}',
	'.lf-app .lf-mbtn{display:flex;align-items:center;gap:8px;white-space:nowrap;cursor:pointer;width:100%;background:none;border:0;border-top:1px solid var(--lf-border);border-radius:0 0 5px 5px;margin-top:4px;padding:8px;color:var(--lf-text);font:inherit;text-align:left}',
	'.lf-app .lf-mbtn:hover{background:var(--lf-hover)}',
	'.lf-mbtn .lf-house-ico{margin:0;width:13px}',
	/* What's new, in the update window (the page's own window: its colours) */
	'.lf-notes{border:1px solid rgba(127,127,127,.35);border-radius:8px;padding:10px 12px;margin:.6em 0;text-align:left}',
	'.lf-notes-text{max-height:min(300px,38vh);overflow-y:auto;overscroll-behavior:contain;margin:.5em 0;padding-right:6px;font-size:92%;line-height:1.5;overflow-wrap:anywhere}',
	'.lf-notes-text h4{font-size:1.05em;font-weight:700;margin:.9em 0 .3em;padding:0;border:0;background:none;color:inherit;text-transform:none;letter-spacing:0}.lf-notes-text h4:first-child{margin-top:0}',
	'.lf-notes-text h5{font-size:1em;font-weight:700;margin:.8em 0 .2em;padding:0;border:0;background:none;color:inherit;opacity:.85}',
	'.lf-notes-text p{margin:.4em 0}.lf-notes-text ul{list-style:disc outside;margin:.2em 0 .6em;padding:0 0 0 1.3em}.lf-notes-text li{list-style:inherit;margin:.25em 0;padding:0}.lf-notes-text .lf-notes-more{list-style:none}',
	'.lf-notes-text code,.lf-notes-text pre{font-family:monospace;font-size:.95em;background:rgba(127,127,127,.18);border:0;border-radius:3px;padding:.05em .3em;color:inherit;white-space:pre-wrap}',
	/* choosing a place (Circle around a location, New zone): in the page's own window */
	'.lf-loc{border:1px solid rgba(127,127,127,.35);border-radius:8px;padding:10px 12px;margin:.5em 0}',
	'.lf-loc-row{display:flex;gap:.5em;align-items:center;flex-wrap:wrap}',
	'.lf-loc-place{flex:1 1 10em;min-width:0;overflow-wrap:anywhere}',
	'.lf-loc-place::before{content:"\\2713";color:#16a34a;color:color-mix(in srgb,#16a34a 70%,currentColor);font-weight:700;margin-right:.4em}',
	'.lf-loc .lf-loc-size{width:6.5em!important;min-width:0}',
	'.lf-loc label,.lf-loc-kind label{display:flex;gap:.5em;align-items:flex-start;margin:.55em 0 0;cursor:pointer;font-weight:normal;text-align:left;width:auto;float:none;padding:0}',
	'.lf-loc label input,.lf-loc-kind label input{flex:none;margin:.25em 0 0}',
	'.lf-testfirst{border:1px solid #d9972b;border-left-width:5px;border-radius:6px;padding:8px 12px;margin:.4em 0 .8em;background:rgba(217,151,43,.12)}',
	'.lf-testfirst ol{margin:.5em 0 0;padding:0 0 0 1.4em}',
	'.lf-testfirst li{margin:.25em 0;list-style:decimal outside;color:inherit}',
	'.lf-testfirst ul{margin:.15em 0 .3em;padding:0 0 0 1.1em}',
	'.lf-testfirst ul li{list-style:disc outside}',
	'.lf-ports-share textarea{width:100%;box-sizing:border-box;font-family:monospace;font-size:85%;resize:vertical}',
	'.lf-app.lf-full.lf-borderless{padding:0}',
	'.lf-app.lf-full.lf-borderless .lf-bar{padding:6px 8px}',
	'.lf-app.lf-full.lf-borderless .lf-notice{padding:0 8px}',
	'.lf-app.lf-full.lf-borderless .lf-notice:empty{display:none}',
	'.lf-app.lf-full.lf-borderless .lf-body{gap:0}',
	'.lf-app.lf-full.lf-borderless .lf-mapwrap,.lf-app.lf-borderless .lf-panel{border-radius:0;border-width:1px 0 0 0}',
	'.lf-app.lf-full{position:fixed;inset:0;z-index:2000;border-radius:0;border:0;display:flex;flex-direction:column;padding:10px;overflow:hidden;margin:0}',
	'.lf-app.lf-full .lf-body{flex:1;min-height:0;grid-template-rows:minmax(0,1fr)}',
	'.lf-app.lf-full .lf-mapwrap,.lf-app.lf-full .lf-panel{height:auto!important;min-height:0}',
	'@media (max-width:960px){.lf-app.lf-full .lf-body{grid-template-rows:minmax(0,1fr) auto}.lf-app.lf-full .lf-panel{max-height:38vh}}',
	'.lf-app.lf-nopanel .lf-body{grid-template-columns:minmax(0,1fr)}',
	'.lf-app.lf-nopanel .lf-panel{display:none}',
	/* a wide screen: the map uses the whole width and the panel floats over its
	   top-right corner (at least 440 pixels: its print a size up, see the
	   container query above), folding away into a tab there - above what covers the
	   map (the welcome card's shade), usable as when it was beside the map. The
	   map leaves the part under the panel out of Fit, zooming out and zooming
	   to a shape (fitPanel); its credits and cards move out from under it. (A
	   narrower screen: the panel below the map, as part of the page.) */
	'.lf-ptab{display:none}',
	'@media (min-width:961px){' +
		'.lf-body{position:relative;grid-template-columns:minmax(0,1fr)}' +
		'.lf-app .lf-panel{position:absolute;top:10px;right:10px;bottom:10px;z-index:6;width:clamp(440px,34%,470px);height:auto;min-height:0;box-shadow:0 10px 30px rgba(0,0,0,.4)}' +
		'.lf-app.lf-borderless .lf-panel{border-radius:8px;border-width:1px}' +
		/* Over the map, the browser gave the panel's text its plain grey edges, softer than
		   the toolbar's: on Windows it sharpens text with the pixels' three colours, but
		   only on a layer it knows to have one background throughout. The panel, with its
		   shadow and round corners, is none; its two halves are. The same for the View
		   menu, a server's window and the hint while drawing: their shadows apart */
		'.lf-app .lf-pinfo,.lf-app .lf-pservers{background:var(--lf-panel);transform:translateZ(0)}' +
		'.lf-app .maplibregl-popup{will-change:auto}' +
		'.lf-app .lf-menu,.lf-app .lf-prompt,.lf-app .maplibregl-popup-content{box-shadow:none;transform:translateZ(0)}' +
		'.lf-app .lf-menu::after,.lf-app .lf-prompt::after,.lf-app .maplibregl-popup-content::after{content:"";position:absolute;inset:-1px;z-index:-1;border-radius:inherit;box-shadow:0 8px 26px rgba(0,0,0,.33);pointer-events:none}' +
		'.lf-app .lf-ptab{display:flex;align-items:center;gap:6px;position:absolute;top:10px;right:10px;z-index:6;margin:0;padding:6px 10px;border-radius:8px;box-shadow:0 4px 14px rgba(0,0,0,.3);background:var(--lf-panel)}' +
		'.lf-app:not(.lf-nopanel) .lf-ptab{right:calc(var(--lf-padr,0px) - 10px);border-radius:8px 0 0 8px;border-right:0;padding:6px 8px}' +
		'.lf-app.lf-pulling .lf-panel,.lf-app.lf-pulling .lf-ptab{pointer-events:none}' +
		'.lf-app .lf-mapwrap .maplibregl-ctrl-bottom-right{right:var(--lf-padr,0px)}' +
		'.lf-app .lf-mapwrap .lf-prompt{left:calc((100% - var(--lf-padr,0px)) / 2);max-width:calc(100% - 24px - var(--lf-padr,0px));transform:translateX(-50%) translateZ(0)}' +
		'.lf-app .lf-mapwrap .lf-message,.lf-app .lf-mapwrap .lf-overlay{padding-right:calc(16px + var(--lf-padr,0px))}' +
	'}',
	'.lf-seg{display:inline-flex;border:1px solid var(--lf-border);border-radius:6px;overflow:hidden}',
	'.lf-app .lf-seg .lf-btn{border:0;border-radius:0;border-right:1px solid var(--lf-border)}',
	'.lf-app .lf-seg .lf-btn:last-child{border-right:0}',
	'.lf-pop-ips{margin-top:4px}',
	/* a spot with several servers: one row each, its own Allow / Block */
	'.lf-pop-list{margin-top:6px;max-height:min(240px,40vh);overflow-y:auto;overscroll-behavior:contain;border-top:1px solid var(--lf-border)}',
	'.lf-pop-row{display:grid;grid-template-columns:auto minmax(0,1fr) auto;align-items:center;gap:6px;padding:4px 2px 4px 0;border-bottom:1px solid var(--lf-border)}',
	'.lf-pop-row .lf-badge{margin-left:0;margin-top:1px}',
	'.lf-pop-ip{min-width:0;display:flex;flex-wrap:wrap;column-gap:5px;align-items:center}',
	'.lf-pop-rowbtns{display:flex;gap:4px}',
	'.lf-app .lf-btn.lf-xs{padding:2px 7px;font-size:11.5px}',
	'.lf-pop-hint{margin-top:4px;color:var(--lf-muted)}',
	'.lf-pop-rule{margin-top:6px;color:var(--lf-muted)}',
	'.lf-pop-actions{display:flex;gap:6px;flex-wrap:wrap;margin-top:8px}',
	'.lf-badge{display:inline-block;font-size:11px;padding:0 5px;border-radius:4px;border:1px solid var(--lf-border);color:var(--lf-muted);margin-left:4px}',
	'.lf-house-ico{display:inline-block;width:14px;height:14px;margin-right:5px;vertical-align:-2px;line-height:0}',
	'.lf-prompt{position:absolute;left:50%;bottom:28px;transform:translateX(-50%);z-index:6;display:flex;gap:8px;align-items:center;flex-wrap:wrap;justify-content:center;max-width:calc(100% - 24px);background:var(--lf-panel);color:var(--lf-text);border:1px solid var(--lf-border);border-radius:8px;padding:8px 12px;box-shadow:0 6px 24px rgba(0,0,0,.35);font-size:13px}',
	'.lf-crow.lf-sel{background:var(--lf-hover);box-shadow:inset 3px 0 0 #3b82f6;border-radius:4px}',
	'.lf-crow{cursor:pointer;padding:1px 2px}',
	'.lf-coord{display:contents}.lf-coord>span,.lf-radius-label{display:none}',
	/* Keep the desktop controls compact. On phones allow touch targets and
	 * long translations to wrap, including when a narrow panel is stacked. */
	'@media (max-width:700px){' +
		'.lf-app{padding:8px;font-size:15px;line-height:1.5}' +
		'.lf-app .lf-panel{scrollbar-gutter:auto}' +
		'.lf-app .lf-panel .lf-muted,.lf-app .lf-panel .lf-version,.lf-app .lf-panel h4,.lf-app .lf-notice{color:color-mix(in srgb,var(--lf-muted) 68%,var(--lf-text))}' +
		'.lf-app .lf-panel .lf-sm,.lf-app .lf-switch,.lf-app .lf-lagrow,.lf-app .lf-laghelp,.lf-app .lf-version{font-size:13.5px;line-height:1.45}' +
		'.lf-app .lf-sec{padding:13px 12px}.lf-app .lf-sec h4{font-size:12px}' +
		'.lf-app .lf-status{margin:7px 0;gap:8px}.lf-app .lf-line{gap:8px}' +
		'.lf-app .lf-sechead{align-items:center;gap:6px 8px;margin-bottom:9px}.lf-app .lf-sechead h4{flex:1 1 auto}' +
		'.lf-app .lf-panel-version{order:3;flex:1 0 100%;min-width:0;overflow-wrap:anywhere}' +
		'.lf-app .lf-panel .lf-btn,.lf-app .lf-panel .lf-update-check{min-height:38px;font-size:14px;padding:7px 10px;overflow-wrap:anywhere}' +
		'.lf-app .lf-panel .lf-input{font-size:16px;min-height:40px}' +
		'.lf-app .lf-panel .lf-laghead .lf-btn{min-width:36px;min-height:36px;padding:4px}' +
		'.lf-app .lf-panel .lf-seg{max-width:100%}.lf-app .lf-panel .lf-seg .lf-btn{flex:1 1 auto;padding:7px 9px}' +
		'.lf-app .lf-panel .lf-units .lf-btn{min-width:48px}' +
		'.lf-app .lf-zonegame{display:grid;grid-template-columns:auto minmax(0,1fr) calc(50% - 4px);row-gap:6px}' +
		'.lf-app .lf-zonegame>span:nth-child(2){grid-column:2/-1;overflow-wrap:anywhere}' +
		'.lf-app .lf-zonegame .lf-portsseen{grid-column:1/3}' +
		'.lf-app .lf-mode .lf-seg{flex:1 1 auto}.lf-app .lf-panel .lf-mode .lf-seg .lf-btn{overflow-wrap:normal;padding:7px 8px}.lf-app .lf-tools{display:grid;grid-template-columns:repeat(2,minmax(0,1fr))}' +
		'.lf-app .lf-burst>span{max-width:100%;flex-wrap:wrap;white-space:normal!important}' +
		'.lf-app .lf-burst>span:last-child{font-size:13px!important;line-height:1.5!important}' +
		'.lf-app .lf-burst input.lf-input{font-size:16px!important;min-width:64px}' +
		'.lf-app .lf-tab{flex-wrap:wrap;min-width:0;overflow-wrap:anywhere;gap:3px 5px;padding:10px 3px;min-height:46px;font-size:14px}' +
		'.lf-app .lf-search{padding:12px;gap:8px}.lf-app .lf-search-opts{flex:1 1 100%;gap:6px}' +
		'.lf-app .lf-search .lf-select{flex:1 1 auto;max-width:100%;font-size:14px;min-height:40px;padding:5px}' +
		'.lf-app .lf-search .lf-btn{flex:1 0 auto}.lf-app .lf-row{padding:12px;gap:9px;align-items:flex-start}' +
		'.lf-app .lf-ip{font-size:14px}.lf-app .lf-row-main>.lf-muted{margin-top:4px}' +
		'.lf-app .lf-pop-ip{row-gap:5px}' +
		'.lf-app .lf-circles{max-height:275px}.lf-app .lf-crow{gap:7px;flex-wrap:wrap;padding:6px 3px;margin:6px 0}' +
		'.lf-app .lf-crow+.lf-crow{border-top:1px solid var(--lf-border)}' +
		'.lf-app .lf-coord{display:block;min-width:0;flex:1 1 45%;order:-1;margin:0;color:var(--lf-muted);font-size:13px;overflow-wrap:anywhere}' +
		'.lf-app .lf-coord>span{display:block;margin-bottom:4px}.lf-app .lf-coord .lf-input{display:block;width:100%;padding:6px}' +
		'.lf-app .lf-crow .lf-num{padding:6px 3px;min-width:32px}.lf-app .lf-crow .lf-btn{min-width:38px}' +
		'.lf-app .lf-crow .lf-rad{width:7ch;min-width:70px;text-align:center}' +
		'.lf-app .lf-radius-label{display:inline;color:var(--lf-muted);font-size:13px;flex:1;min-width:0;overflow-wrap:anywhere}' +
		'.lf-app .lf-radius-unit{margin-right:auto}.lf-app .lf-poly .lf-sm{min-width:0;overflow-wrap:anywhere}' +
		/* the toolbar in even rows: the zone; drawing; the map's views; the page's */
		'.lf-app .lf-bar>.lf-spacer{display:none}' +
		'.lf-app .lf-bar .lf-btn,.lf-app .lf-bar .lf-select{min-height:40px;padding:6px 8px;font-size:14px}' +
		'.lf-app:not(.lf-full) .lf-bar{display:grid;grid-template-columns:repeat(12,minmax(0,1fr));gap:6px;align-items:stretch}' +
		'.lf-app:not(.lf-full) .lf-bar>*{grid-column:span 4;width:100%;min-width:0;overflow-wrap:anywhere}' +
		'.lf-app:not(.lf-full) .lf-bar>.lf-b-draw{grid-column:span 6}' +
		'.lf-app:not(.lf-full) .lf-bar>.lf-b-row{grid-column:1/-1}' +
		'.lf-app:not(.lf-full) .lf-bar>.lf-b-panel{grid-column:span 3}' +
		'.lf-app:not(.lf-full) .lf-bar>.lf-b-map,.lf-app:not(.lf-full) .lf-menuwrap>.lf-btn,.lf-app:not(.lf-full) .lf-bar>.lf-b-panel{padding:6px 3px;font-size:13.5px}.lf-app:not(.lf-full) .lf-menuwrap>.lf-btn{height:100%}' +
		'.lf-app:not(.lf-full) .lf-bar>.lf-b-theme{grid-column:span 5}' +
		'.lf-app:not(.lf-full) .lf-menu{left:auto;right:0}' +
		/* full screen: one row to swipe sideways, so the map gets the room (its way
		   out and Save first) */
		'.lf-app.lf-full .lf-bar{flex:none;flex-wrap:nowrap;gap:6px;overflow-x:auto;overscroll-behavior-x:contain;scrollbar-width:none}' +
		'.lf-app.lf-full .lf-bar::-webkit-scrollbar{display:none}' +
		'.lf-app.lf-full .lf-bar>*{flex:none}.lf-app.lf-full .lf-bar .lf-btn{white-space:nowrap}' +
		'.lf-app.lf-full .lf-bar>.lf-b-full{order:-2}.lf-app.lf-full .lf-savebar{order:-1;flex-wrap:nowrap}' +
		'.lf-app.lf-full .lf-menu{position:fixed;top:56px;left:8px;right:8px;max-height:calc(100% - 70px);overflow-y:auto}' +
		'.lf-app.lf-full .lf-notice{margin:6px 0;font-size:13px;line-height:1.35}.lf-app.lf-full .lf-body{gap:8px}' +
		'.lf-app .lf-menuwrap>.lf-btn{width:100%}.lf-app .lf-mitem,.lf-app .lf-mbtn{min-height:40px}' +
		/* A list of servers can be taller than the space above or below a
		 * marker. Keep its actions reachable inside a single scrolling card. */
		'.lf-app .lf-server-popup{top:auto;bottom:28px;left:8px;right:8px;margin:auto;transform:none!important;max-width:400px!important;max-height:calc(50% - 24px);flex-direction:column;align-items:stretch}' +
		'.lf-app .lf-server-popup[class*="popup-anchor-bottom"]{top:8px;bottom:auto}' +
		'.lf-app .lf-server-popup .maplibregl-popup-tip{display:none}' +
		'.lf-app .lf-server-popup .maplibregl-popup-content{border-radius:12px;display:flex;min-height:0;padding:0;font-size:14px;line-height:1.45}' +
		'.lf-app .maplibregl-popup-content{--lf-x:36px}' +
		'.lf-app .lf-server-popup .maplibregl-popup-content>div{width:100%;overflow-y:auto;overscroll-behavior:contain;padding:12px}' +
		'.lf-app .lf-server-popup .lf-pop-list{max-height:none;overflow:visible}' +
		/* a server and its buttons in one line where they fit (an IPv6 address: its buttons below) */
		'.lf-app .lf-pop-row{display:flex;flex-wrap:wrap;gap:6px 8px;padding:7px 0}.lf-app .lf-pop-ip{flex:1 1 auto;max-width:calc(100% - 20px)}' +
		'.lf-app .lf-pop-rowbtns{margin-left:auto;flex-wrap:wrap;max-width:100%}' +
		'.lf-app .lf-mapwrap .lf-prompt{left:8px;right:8px;bottom:10px;transform:none;max-width:none;padding:9px 8px;line-height:1.4;gap:7px 5px}.lf-app .lf-prompt>span{flex:1 1 100%;text-align:center}.lf-app .lf-prompt .lf-btn{min-height:38px;font-size:13px;padding:6px 7px}' +
		'.lf-app .maplibregl-ctrl-group button{width:36px;height:36px}' +
		'.lf-app .maplibregl-ctrl-attrib{font-size:10.5px;line-height:1.5}' +
		'.lf-app .lf-pop-rowbtns .lf-btn,.lf-app .lf-pop-actions .lf-btn{min-height:36px;font-size:13px;padding:6px 9px}' +
	'}',
	/* shape handles: the dot you see, inside a target big enough for a finger on touch screens */
	/* a server appearing: its dot pulses three times, a second apart - a ring
	   rippling out of it each time (pulseNew); the rings only grow and fade, on the
	   effects' clock of 20 steps a second */
	'.lf-pulse{position:relative;width:0;height:0;pointer-events:none}',
	'.lf-pulse i{position:absolute;left:-14px;top:-14px;width:28px;height:28px;border-radius:50%;border:2px solid var(--lf-pulse);box-shadow:0 0 8px var(--lf-pulse);opacity:0;animation:lf-pulse 1s steps(20) forwards}',
	'.lf-pulse i:nth-child(2){animation-delay:1s}.lf-pulse i:nth-child(3){animation-delay:2s}',
	'@keyframes lf-pulse{from{transform:scale(.35);opacity:1}to{transform:scale(2.4);opacity:0}}',
	'.lf-handle{display:flex;align-items:center;justify-content:center;touch-action:none;-webkit-touch-callout:none;-webkit-user-select:none;user-select:none;-webkit-tap-highlight-color:transparent}',
	'.lf-hdot{flex:none;box-shadow:0 0 3px rgba(0,0,0,.6);pointer-events:none}',
	'.lf-h-vertex .lf-hdot{width:11px;height:11px;border-radius:2px}',
	'.lf-h-centre .lf-hdot{width:16px;height:16px;border-radius:50%}',
	'.lf-h-edge .lf-hdot{width:12px;height:12px;border-radius:50%}',
	'@media (pointer: coarse){.lf-handle{width:44px;height:44px}.lf-h-vertex .lf-hdot{width:16px;height:16px;border-radius:3px}.lf-h-centre .lf-hdot{width:22px;height:22px}.lf-h-edge .lf-hdot{width:18px;height:18px}}',
	'.lf-handle.lf-pressing .lf-hdot{transform:scale(1.35);transition:transform .45s}'
].join('\n');

function injectCss() {
	if (document.getElementById('lobbyfence-css'))
		return;
	var el = document.createElement('style');
	el.id = 'lobbyfence-css';
	el.textContent = STYLE_CSS;
	document.head.appendChild(el);
}

/* ------------------------------------------------------------- geometry */

function toRad(d) { return d * Math.PI / 180; }
function toDeg(r) { return r * 180 / Math.PI; }
function wrapLon(lon) { return ((lon + 540) % 360) - 180; }

function distanceKm(lat1, lon1, lat2, lon2) {
	var dla = toRad(lat2 - lat1), dlo = toRad(lon2 - lon1);
	var a = Math.sin(dla / 2) * Math.sin(dla / 2) +
		Math.cos(toRad(lat1)) * Math.cos(toRad(lat2)) * Math.sin(dlo / 2) * Math.sin(dlo / 2);
	return EARTH_KM * 2 * Math.atan2(Math.sqrt(Math.min(1, a)), Math.sqrt(Math.max(0, 1 - a)));
}

/* Circles are round on the flat (Web-Mercator) map: the radius is the
 * distance east-west at the circle's middle, and "inside" is decided in the
 * map's plane, like polygons - the router does exactly the same (in_circle in
 * lobbyfence.awk). They used to cover the same km in every direction, which
 * the flat map showed as an oval growing taller than wide (a user's recording).
 * circleMerc: the middle (x: radians of longitude, y: Mercator y) and the
 * radius in those units. */
function circleMerc(c) {
	var la = Math.max(-85.05, Math.min(85.05, c.lat));
	return { x: toRad(c.lon), y: mercY(la), r: c.r / EARTH_KM / Math.cos(toRad(la)) };
}

/* how far a place is from a circle's middle, in circle radii (inside: <= 1);
   the nearest way round the world */
function circleReach(c, lat, lon) {
	var m = circleMerc(c), dx = toRad(wrapLon(lon - c.lon)), dy = mercY(lat) - m.y;
	return Math.sqrt(dx * dx + dy * dy) / m.r;
}

function inCircle(c, lat, lon) {
	var m = circleMerc(c), dx = toRad(wrapLon(lon - c.lon)), dy = mercY(lat) - m.y;
	return dx * dx + dy * dy <= m.r * m.r;
}

/* [lon, lat] on a circle's edge, `a` degrees clockwise from straight up (on the flat map) */
function circlePoint(c, a) {
	var m = circleMerc(c), t = toRad(a);
	return [ c.lon + toDeg(m.r * Math.sin(t)), invMercDeg(toDeg(m.y + m.r * Math.cos(t))) ];
}

/* the circle whose edge a handle dragged to lat/lon is on: its radius (km), where
 * on it (degrees clockwise from up), and `out`: dragged past the world's side
 * or its top or bottom (going on round the world there would shrink it) */
function circleThrough(c, lat, lon) {
	var m = circleMerc(c), dx = toRad(lon - c.lon), dy = mercY(lat) - m.y;
	var out = Math.abs(dx) >= Math.PI || Math.abs(lat) >= 85;
	dx = Math.max(-Math.PI, Math.min(Math.PI, dx));
	return { r: Math.sqrt(dx * dx + dy * dy) * EARTH_KM * Math.cos(toRad(Math.max(-85.05, Math.min(85.05, c.lat)))),
		a: toDeg(Math.atan2(dx, dy)), out: out && Math.sqrt(dx * dx + dy * dy) >= Math.PI };
}

/* the radius (km) at which a circle takes in the whole map: out to the map's
   farthest corner from its middle. Radii were capped at 20 000 km, short of
   that, so a big circle never quite took the map over (a user's recording). */
function circleCoverKm(c) {
	var la = Math.max(-85.05, Math.min(85.05, c.lat)), y = Math.abs(mercY(la)) + mercY(90);
	return Math.ceil(Math.sqrt(Math.PI * Math.PI + y * y) * EARTH_KM * Math.cos(toRad(la)));
}

/* where a circle's edge handle sits: on its edge `a` degrees clockwise from up,
   or - once the edge is past the map - at the map's edge on that line, so it can
   still be grabbed to make the circle smaller (`room`: that many degrees short
   of the map's sides, 1 without it) */
function circleHandle(c, a, back, room) {
	var m = circleMerc(c), t = toRad(a), s = Math.sin(t), co = Math.cos(t), lim = mercY(84), d = m.r;
	if (Math.abs(s) > 1e-9) d = Math.min(d, toRad(180 - (room || 1) + (s > 0 ? -wrapLon(c.lon) : wrapLon(c.lon))) / Math.abs(s));   /* (on the world as drawn) */
	if (Math.abs(co) > 1e-9) d = Math.min(d, ((co > 0 ? lim : -lim) - m.y) / co);
	if (d < Math.min(m.r, 0.05) && !back)
		return circleHandle(c, a + 180, true, room);   /* (a middle at the map's very top: the other way) */
	if (d >= m.r)
		return circlePoint(c, a);   /* (on its edge) */
	d = Math.max(0, d);
	return [ wrapLon(c.lon) + toDeg(d * s), invMercDeg(toDeg(Math.max(-lim, Math.min(lim, m.y + d * co)))) ];
}

/* A circle for the map: `rings`, the polygon to fill (GeoJSON coordinates),
 * and `edge`, the lines to draw round it. A circle wider than the world is cut
 * to one world's width round its middle (the rest is the same ground again);
 * one past the top or bottom of the map is cut there, at latitude 90 so a
 * globe fills the pole cap from it. Neither cut is part of the edge - drawn,
 * they showed as a line straight up the map. Longitudes stay within a turn of 0. */
function circleShape(c, steps) {
	var m = circleMerc(c), top = mercY(90), n = steps || Math.min(360, Math.max(96, Math.ceil(c.r / 30)));
	var ring = [], cut = [], line = [], runs = [], run = null, i, t, dx, y, cx, cy;
	for (i = 0; i <= n; i++) {
		t = 2 * Math.PI * (i % n) / n;
		dx = m.r * Math.sin(t); y = m.y + m.r * Math.cos(t);
		cx = Math.abs(dx) > Math.PI; cy = Math.abs(y) > top;
		dx = Math.max(-Math.PI, Math.min(Math.PI, dx));
		y = Math.max(-top, Math.min(top, y));
		line.push([ c.lon + toDeg(dx), invMercDeg(toDeg(y)) ]);
		ring.push([ c.lon + toDeg(dx), cy ? (y > 0 ? 90 : -90) : invMercDeg(toDeg(y)) ]);
		cut.push(cx || cy);
	}
	/* the edge: the runs between cuts, each reaching to the cut either side */
	for (i = 0; i <= n; i++) {
		if (!cut[i]) {
			if (!run) runs.push(run = i > 0 && cut[i - 1] ? [ line[i - 1] ] : []);
			run.push(line[i]);
		}
		else if (run) {
			run.push(line[i]);
			run = null;
		}
	}
	if (runs.length > 1 && !cut[0] && !cut[n])
		runs[0] = runs.pop().concat(runs[0].slice(1));   /* (round past the start: one run) */
	return { rings: [ ring ], edge: runs.filter(function(r) { return r.length > 1; }) };
}

/* the map area that shows a circle whole */
function circleBounds(c) {
	var b = ringBounds(circleShape(c, 64).rings[0]);
	b[0][1] = Math.max(b[0][1], WORLD_BOUNDS[0][1]); b[1][1] = Math.min(b[1][1], WORLD_BOUNDS[1][1]);
	if (b[1][0] - b[0][0] >= 359.9)
		b[0][0] = -180, b[1][0] = 180;
	return b;
}

function ringBounds(ring) {
	var b = [ [ Infinity, Infinity ], [ -Infinity, -Infinity ] ];
	ring.forEach(function(p) {
		b[0][0] = Math.min(b[0][0], p[0]); b[0][1] = Math.min(b[0][1], p[1]);
		b[1][0] = Math.max(b[1][0], p[0]); b[1][1] = Math.max(b[1][1], p[1]);
	});
	return b;
}

/* --------------------------------------------------------------- parsing */

function parseCircles(list) {
	var out = [];
	L.toArray(list).forEach(function(item) {
		var p = String(item).split(',');
		if (p.length !== 3)
			return;
		var lat = +p[0], lon = +p[1], r = +p[2];
		if (isFinite(lat) && isFinite(lon) && isFinite(r) && r > 0 &&
		    lat >= -90 && lat <= 90 && lon >= -180 && lon <= 180)
			out.push({ lat: lat, lon: lon, r: r });
	});
	return out;
}

function formatCircle(c) {
	return [ c.lat.toFixed(4), wrapLon(c.lon).toFixed(4), Math.max(1, Math.round(c.r)) ].join(',');
}

/* "<ip> <state> <lat|-> <lon|-> <cc|--> <lastseen>" per line, as written by the router */
function parseServers(text) {
	var rows = [];
	String(text || '').split(/\n/).forEach(function(line) {
		var f = line.trim().split(/\s+/);
		if (f.length < 5 || !/^[0-9a-fA-F:.]+$/.test(f[0]))
			return;
		var located = f[2] !== '-' && f[3] !== '-';
		var lat = located ? +f[2] : null, lon = located ? +f[3] : null;
		if (located && (!isFinite(lat) || !isFinite(lon)))
			return;
		rows.push({
			ip: f[0], state: f[1], lat: lat, lon: lon,
			cc: /^[A-Z]{2}$/.test(f[4]) ? f[4] : '',
			ts: +f[5] || 0
		});
	});
	return rows;
}

/* ------------------------------------------------------------ formatting */

function flag(cc) {
	if (!/^[A-Z]{2}$/.test(cc || ''))
		return '';
	return String.fromCodePoint(127462 + cc.charCodeAt(0) - 65, 127462 + cc.charCodeAt(1) - 65);
}

function ago(ts, now) {
	var s = Math.floor((now || Date.now() / 1000) - ts);
	if (!ts || ts <= 0) return _('never');
	if (s < 60) return _('just now');
	if (s < 3600) return nfmt(_('%d min ago'), Math.floor(s / 60));
	if (s < 172800) return nfmt(_('%d h ago'), Math.floor(s / 3600));
	return nfmt(_('%d days ago'), Math.floor(s / 86400));
}

/* numbers written the page's language's way (lf-i18n.js): 14,613 - 14.613
   (German) - 14 613 (French); opts: Intl.NumberFormat's */
function fmtNum(n, opts) {
	var I = window.LFI18N;
	if (I && typeof I.num === 'function')
		return I.num(+n || 0, opts);
	try { return (+n || 0).toLocaleString(pageLocale(), opts); }
	catch (e) { return String(+n || 0); }
}

/* A number box in the page's language: 48.8566 (English, Chinese, Japanese,
 * Korean) - 48,8566 (German, French, Russian ...). The browser's own number
 * box writes numbers its own way (the browser's or computer's settings, not
 * the page's), and a typed "39,5" became 395 there. A box shows no thousands
 * marks (it is for typing); it takes either decimal mark, a whole number with
 * the language's thousands mark (1.129 in German), and the wide digits and
 * marks of Chinese and Japanese input (３９。５). ↑ / ↓ step it. */
var numMarksOf = {};
function numMarks() {
	var loc = pageLocale(), m = numMarksOf[loc];
	if (m)
		return m;
	m = { dec: '.', grp: ',' };
	try {
		new Intl.NumberFormat(loc).formatToParts(12345.6).forEach(function(p) {
			if (p.type === 'decimal') m.dec = p.value;
			if (p.type === 'group') m.grp = p.value;
		});
	}
	catch (e) {}
	return (numMarksOf[loc] = m);
}
function numShow(v, minD, maxD) {
	var k = Math.pow(10, maxD || 0);
	v = Math.round((+v || 0) * k) / k + 0;   /* (+ 0: no "-0") */
	return fmtNum(v, { useGrouping: false, minimumFractionDigits: minD || 0, maximumFractionDigits: maxD || 0 });
}
function numRead(s, whole) {
	var m = numMarks(), t = String(s == null ? '' : s)
		.replace(/[０-９]/g, function(c) { return String.fromCharCode(c.charCodeAt(0) - 0xFEE0); })
		.replace(/[．。｡]/g, '.').replace(/[，、]/g, ',').replace(/＋/g, '+')
		.replace(/[‐-—−－]/g, '-')
		.replace(/[\s  '’]/g, '');
	if (whole && (m.grp === '.' || m.grp === ',') && new RegExp('^[-+]?\\d{1,3}(\\' + m.grp + '\\d{3})+$').test(t))
		t = t.split(m.grp).join('');
	if (!/^[-+]?(\d+([.,]\d*)?|[.,]\d+)$/.test(t))
		return NaN;
	return parseFloat(t.replace(',', '.'));
}
/* o: { value, min, max, step, minD, maxD (decimals), cls, title, style, change(v) }:
   change() gets a number from min to max. For live map edits, live(v)
   returns the accepted value. Keep the user's text and caret until commit. */
function numBox(o) {
	var shown = +o.value || 0, pending = false, input, a;
	function show(v) { return numShow(v, o.minD, o.maxD); }
	function edit(done) {
		var v = numRead(input.value, !o.maxD);
		pending = !done;
		if (isFinite(v) && v >= o.min && v <= o.max && v !== shown)
			shown = o.live(v);
		if (done)
			input.value = show(shown);
	}
	function commit() {
		if (o.live) return edit(true);
		var v = numRead(input.value, !o.maxD);
		pending = false;
		if (!isFinite(v) || v < o.min || v > o.max) {
			input.value = show(shown);
			return;
		}
		shown = v;
		input.value = show(v);
		o.change(v);
	}
	a = {
		'type': 'text', 'autocomplete': 'off', 'spellcheck': 'false', 'class': o.cls, 'value': show(shown),
		'change': commit,
		'blur': function() { if (pending) commit(); },
		'keydown': function(ev) {
			var v;
			if (ev.key === 'Enter' && pending) {
				if (o.live) { ev.preventDefault(); ev.stopPropagation(); }
				commit();
				return;
			}
			if (ev.key !== 'ArrowUp' && ev.key !== 'ArrowDown')
				return;
			ev.preventDefault();
			v = numRead(input.value, !o.maxD);
			v = Math.min(o.max, Math.max(o.min, (isFinite(v) ? v : shown) + (ev.key === 'ArrowUp' ? 1 : -1) * (o.step || 1)));
			input.value = show(v);
			pending = true;
			if (o.live) edit(false);
		}
	};
	if (o.live) {
		a.input = function(ev) { if (!ev.isComposing) edit(false); };
		a.compositionend = function() { edit(false); };
	}
	/* the phone's keypad for numbers - not where a number can be negative (it has no minus) */
	if (o.min >= 0)
		a.inputmode = o.maxD ? 'decimal' : 'numeric';
	if (o.title)
		a.title = o.title;
	if (o.style)
		a.style = o.style;
	input = E('input', a);
	return input;
}

/* a share in per cent, 0-100: "0.5%", "0,5 %" (German), "%0,5" (Turkish) */
function fmtPct(p) {
	return fmtNum((+p || 0) / 100, { style: 'percent', maximumFractionDigits: 2 });
}

/* LuCI's .format(), each %d number written as fmtNum() writes it - format()
   alone writes digits only ("14613" in every language) */
function nfmt(s) {
	var I = window.LFI18N, a = Array.prototype.slice.call(arguments, 1), k = 0;
	if (I && typeof I.fmt === 'function')
		return I.fmt.apply(I, arguments);
	/* (no lf-i18n.js: English, the same way) */
	s = String(s).replace(/%('.|0| )?(-)?(\d+)?(\.\d+)?([%a-zA-Z])/g, function(all, pad, minus, width, prec, type) {
		var i;
		if (type === '%')
			return all;
		i = k++;
		if (all !== '%d' || i >= a.length)
			return all;
		a[i] = fmtNum(Math.floor(+a[i] || 0));
		return '%s';
	});
	return s.format.apply(s, a);
}

/* a zone's name as the page shows it: one named after its game on an English
   page ("Fortnite") shows the game's name in the page's language (lf-i18n.js) -
   on the router it keeps the name it has */
function zoneShown(sec, id) {
	var I = window.LFI18N, l = sec && sec.label;
	if (l && I && typeof I.zoneName === 'function')
		l = I.zoneName(l, sec.game);
	return l || id || '';
}

/* the page's language for numbers, dates and times: "Dec 6 03:32", "12月6日 03:32" */
function pageLocale() {
	var I = window.LFI18N, l = I && I.lang;
	if (I && I.locale)
		return I.locale;
	if (!l || l === 'en') return 'en';
	l = l.split('-');
	return l[0] + (l[1] ? '-' + l[1].toUpperCase() : '');
}
function shortWhen(t) {
	var d = new Date(t * 1000), loc = pageLocale();
	try {
		return d.toLocaleDateString(loc, { month: 'short', day: 'numeric' }) + ' ' +
			d.toLocaleTimeString(loc, { hour: '2-digit', minute: '2-digit' });
	}
	catch (e) { return d.toISOString().replace('T', ' ').slice(0, 16); }
}

function dot(colour) {
	return E('span', { 'class': 'lf-dot', 'style': 'background:' + colour });
}

/* ---------------------------------------------------------- presets */

/* the ports of Epic's games (Fortnite) */
var EPIC_PORTS = [ '3478-3479', '5060', '5062', '6250', '12000-65000' ];
/* mobile games find their match over TCP: 443 (HTTPS, used by most of them)
 * plus the TCP ports the big mobile games are known to use - Call of Duty:
 * Mobile (Activision: 443, 65010 lobby, 65050 chat; players: 3013, 18082),
 * PUBG Mobile (10012, 17500), Free Fire (39003, 39698, 39779), Mobile Legends
 * (5001, 5003, 9001, 30000-30999), Arena of Valor (10001-10094), Clash games
 * (9330-9340), Dragon Nest (10514) */
var MOBILE_TCP_PORTS = [ '443', '3013', '5001', '5003', '9001', '9330-9340', '10001-10094', '10514', '17500', '18082',
	'30000-30999', '39003', '39698', '39779', '65010', '65050' ];
/*
 * Ports per game, as published by the developer ("official") or as reported
 * by players ("community"). remote = the game server's port; either = the
 * port on either side (consoles that always play from the same port).
 * (Made in a function: names and notes are in the page's language, so they
 * are made again once its translations are in - see staticTables. Labels are
 * in English here, marked with N_ for the catalogs; aka: names a game had
 * before, which zones may still have.)
 */
var PRESET_GROUPS, PLATFORMS, UNMEASURED_NOTE, ROBLOX_NOTE, FIGHTING_NOTE, PRESETS;
function presetTable() {
	PRESET_GROUPS = [
		[ 'any', _('Any game') ],
		[ 'pc', _('PC & console') ],
		[ 'fighting', _('Fighting games') ],
		[ 'mobile', _('Mobile') ]
	];
	/* the device a PC & console game runs on - some games use other ports on each
	   ([ id, name, a console ]) */
	PLATFORMS = [ [ 'pc', _('PC') ], [ 'ps', _('PlayStation'), true ], [ 'xbox', _('Xbox'), true ],
		[ 'switch', _('Nintendo Switch'), true ] ];
	/* games whose match ports nobody has published or measured yet: every UDP port for now */
	UNMEASURED_NOTE = _('Narrow it with Ports… after a few matches.');
	/* Roblox picks a server port from its range for each game (Roblox support) */
	ROBLOX_NOTE = _('Voice and video calls on this device (Discord and the like) use these ports too.');
	/* fighting games: a match is the two players' consoles or PCs, directly */
	FIGHTING_NOTE = _('Peer-to-peer: you play the other player\'s console or PC directly, so it is where they are that counts.');
	PRESETS = [
		{ id: 'any_udp', group: 'any', label: N_('Any game (all UDP traffic)'), name: N_('Any game'), proto: 'udp', remote: [ '1024-65535' ],
		  note: _('Works for every game, including ones not listed. Voice and video calls from this device are checked as well, so start in Monitor mode.') },

		{ id: 'any_mobile', group: 'any', label: N_('Any mobile game (TCP 443 + mobile game ports)'), name: N_('Mobile games'), proto: 'tcp',
		  remote: MOBILE_TCP_PORTS, mode: 'enforce', burst: 0,
		  note: _('For a phone or tablet: mobile games pick their servers over TCP, mostly port 443. Apps and websites on this device use TCP 443 too, so the ones whose servers are outside the region won\'t load while the zone filters - start in Monitor mode, use Always allow for what you need, or switch the zone off when you are not playing. Starts in Enforce (not Strict), so a new server works until it has been located.') },

		{ id: 'custom', group: 'any', label: N_('Custom (your own ports)'), name: '', proto: 'udp', remote: [], custom: true,
		  note: _('Enter the game\'s server ports yourself and give the zone a name.') },

		/* PC & console games, A to Z */
		{ id: 'apex', group: 'pc', label: N_('Apex Legends'), proto: 'udp', remote: [ '1024-65535' ], source: _('players\' routers'), wide: true, burst: 2,
		  platforms: {
			pc: [ '7700-7799', '8100-8199', '9000-9099', '10000-10599', '10700-10899', '15000-15099', '22200-22299', '27000-27199', '49000-49099' ],
			ps: [ '1000-1099', '1900-1999', '3000-3199', '7700-7799', '8100-8199', '10000-10999', '27000-27199', '27500-27599', '34100-34199' ]
		  },
		  note: _('PC and PlayStation: the ports players\' routers saw in matches. Xbox and Nintendo Switch (not measured yet): every UDP port - narrow it with Ports… after a few matches.') },
		{ id: 'arcraiders', group: 'pc', label: N_('ARC Raiders'), proto: 'udp', remote: [ '1024-65535' ], unmeasured: true, wide: true, note: UNMEASURED_NOTE },
		{ id: 'battlefield', group: 'pc', label: N_('Battlefield series'), proto: 'udp', remote: [ '1024-65535' ], unmeasured: true, wide: true, note: UNMEASURED_NOTE },
		/* allow: the game's own matchmaking service, always allowed - Demonware's network
		   (AS60229, Activision's online services; the geolocation service puts it in Las
		   Vegas, and in strict mode an Asus router's zone found no matches until its
		   two addresses were allowed by hand) */
		{ id: 'cod', group: 'pc', label: N_('Call of Duty series'), proto: 'udp', either: [ '3074-3079' ], source: 'Activision', official: true, burst: 0,
		  allow: [ '185.34.106.0/23' ],
		  note: _('Its matchmaking service (Demonware) is always allowed: the geolocation service puts it in Las Vegas, and the game finds no matches without it.') },
		{ id: 'valve', group: 'pc', label: N_('Counter-Strike 2 / Dota 2'), proto: 'udp', remote: [ '27000-27100' ], source: _('Steam players') },
		{ id: 'dbd', group: 'pc', label: N_('Dead by Daylight'), proto: 'udp', remote: [ '1024-65535' ], unmeasured: true, wide: true, note: UNMEASURED_NOTE },
		{ id: 'eafc', group: 'pc', label: N_('EA SPORTS FC 26'), proto: 'udp', remote: [ '1024-65535' ], unmeasured: true, wide: true, note: UNMEASURED_NOTE },
		{ id: 'fortnite', group: 'pc', label: N_('Fortnite'), proto: 'udp', remote: EPIC_PORTS, source: 'Epic Games', official: true, wide: true, burst: 2,
		  platforms: {
			pc: [ '9000-9199', '10500-10599', '15000-15199', '22200-22299', '30300-30399', '32900-32999', '35000-35099', '36800-36899', '39200-39299', '45100-45199' ],
			ps: [ '9000-9199', '10100-10199', '15000-15199', '22200-22299', '36300-36399', '37500-37599', '39900-39999', '41700-41799', '42100-42199', '48200-48299', '51100-51199', '53700-53799', '56100-56199' ]
		  } },
		{ id: 'lol', group: 'pc', label: N_('League of Legends'), proto: 'udp', remote: [ '5000-5500' ], source: 'Riot Games', official: true },
		/* PlayStation, December 2026: matches on 7775 and 7788, its pings to the data centres on
		   9990 and 9991. PC, the same month (Wireshark, one evening): matches on 7777, 7786 and 7790,
		   the servers' checks on 7775, a small connection for as long as the match on 5511, the
		   pings on 9990 and 9991. tcp: server ports to filter over TCP as well - when its server is
		   blocked over UDP, it goes on with it over TCP (7791; the pings 8880, 8881). relays: and
		   then through a relay, on another high port each time - an accelerator that answers from
		   the nearest of its entries all over the world, wherever the match is (Alibaba Cloud's,
		   Amazon's: always blocked), or an ordinary server (its location counts) */
		{ id: 'marvelrivals', group: 'pc', label: N_('Marvel Rivals'), proto: 'udp', remote: [ '1024-65535' ], source: _('players\' routers'), wide: true,
		  tcp: [ '7700-7799', '8800-8899' ], relays: true,
		  platforms: { pc: [ '5500-5599', '7700-7799', '9900-9999' ], ps: [ '7700-7799', '9900-9999' ] },
		  note: _('PC and PlayStation: the ports players\' routers saw in matches. Xbox and Nintendo Switch (not measured yet): every UDP port - narrow it with Ports… after a few matches.'),
		  more: _('When its server is blocked it goes on over TCP, then through relays, on another high port each time. So its ports are filtered over TCP too, and relays are blocked: every server on a UDP port from 10000 on is checked as well - also those of voice chats on this device.') },
		/* Java Edition servers listen on TCP 25565, Bedrock Edition ones (consoles, phones,
		   Windows) on UDP 19132 (IPv6: 19133) - Mojang's defaults; a server can use another port */
		{ id: 'minecraft', group: 'pc', label: N_('Minecraft'), proto: 'both', remote: [ '19132-19133', '25565' ], source: 'Mojang', official: true,
		  note: _('Java Edition servers use TCP 25565, Bedrock Edition (consoles, phones, Windows) UDP 19132-19133. A server on another port: add it with Ports….') },
		/* (called Overwatch 2 until February 2026. PlayStation: five matches in a row on
		   26507-26592; its servers have used 26503 and up since the first Overwatch) */
		{ id: 'overwatch', group: 'pc', label: N_('Overwatch'), aka: [ 'Overwatch 2' ], proto: 'udp', remote: [ '3478-3479', '5060', '5062', '6250', '12000-64000' ], source: 'Blizzard', official: true, wide: true,
		  platforms: { ps: [ '26500-26599' ] } },
		{ id: 'pubg', group: 'pc', label: N_('PUBG: BATTLEGROUNDS'), name: N_('PUBG'), proto: 'udp', remote: [ '1024-65535' ], unmeasured: true, wide: true, note: UNMEASURED_NOTE },
		{ id: 'r6', group: 'pc', label: N_('Rainbow Six Siege X'), proto: 'udp', remote: [ '3074', '6015', '10000-10099' ], source: _('players') },
		{ id: 'roblox', group: 'pc', label: N_('Roblox'), proto: 'udp', remote: [ '49152-65535' ], source: 'Roblox', official: true, wide: true, note: ROBLOX_NOTE },
		{ id: 'rocketleague', group: 'pc', label: N_('Rocket League'), proto: 'udp', remote: [ '7000-9000' ], source: 'Psyonix', official: true },
		/* GTA Online and Red Dead Online - peer-to-peer: the session's players connect to
		   each other, from 6672 when they can (the id stays "gta" for zones made before) */
		{ id: 'gta', group: 'pc', label: N_('Rockstar Games'), proto: 'udp', either: [ '6672', '61455-61458' ],
		  source: 'Rockstar Games', official: true, burst: 0,
		  note: _('GTA Online and Red Dead Online. Peer-to-peer: the other players connect to you directly, so it is where they are that counts - the smaller the region, the fewer players in your session.') },
		{ id: 'thefinals', group: 'pc', label: N_('THE FINALS'), proto: 'udp', remote: [ '1024-65535' ], source: _('players\' routers'), wide: true,
		  platforms: {
			pc: [ '7200-7299', '7600-7699', '7800-7999', '21100-21199', '32800-32899', '33100-33199', '34800-34899', '41900-41999', '45000-45099',
				'46800-46899', '47700-47799', '48700-48799', '51700-51799', '58200-58299' ],
			ps: [ '7000-7399', '7500-7999', '39900-39999', '52000-52099', '56300-56399' ]
		  },
		  note: _('PC and PlayStation: the ports players\' routers saw in matches. Xbox and Nintendo Switch (not measured yet): every UDP port - narrow it with Ports… after a few matches.') },
		{ id: 'valorant', group: 'pc', label: N_('VALORANT'), proto: 'udp', remote: [ '7000-8000', '8180-8181' ], source: 'Riot Games', official: true },

		/* fighting games, A to Z - peer-to-peer: never open for a burst of players (0) */
		{ id: 'dbx2', group: 'fighting', label: N_('Dragon Ball Xenoverse 2'), proto: 'udp', remote: [ '1024-65535' ], source: _('players\' routers'), wide: true, burst: 0,
		  platforms: {
			pc: [ '3400-3499', '4100-4299', '27000-27199' ],
			ps: [ '1900-2099', '3300-3499', '3600-3699', '8500-8599', '8700-8799', '9500-9599', '22700-22799', '23900-23999', '31500-31599',
				'32400-32499', '40800-40899', '43400-43499', '45400-45499', '47400-47499', '52200-52499', '54800-54899', '56200-56299',
				'57800-57899', '59400-59499', '60000-60099' ]
		  },
		  note: FIGHTING_NOTE + ' ' + _('PC and PlayStation: the ports players\' routers saw in matches. Xbox and Nintendo Switch (not measured yet): every UDP port - narrow it with Ports… after a few matches.') },
		{ id: 'dbsz', group: 'fighting', label: N_('Dragon Ball: Sparking! ZERO'), proto: 'udp', remote: [ '1024-65535' ], unmeasured: true, wide: true, burst: 0,
		  note: FIGHTING_NOTE + ' ' + UNMEASURED_NOTE },
		{ id: 'ggst', group: 'fighting', label: N_('Guilty Gear -Strive-'), proto: 'udp', remote: [ '1024-65535' ], unmeasured: true, wide: true, burst: 0,
		  note: FIGHTING_NOTE + ' ' + UNMEASURED_NOTE },
		{ id: 'mk1', group: 'fighting', label: N_('Mortal Kombat 1'), proto: 'udp', remote: [ '1024-65535' ], unmeasured: true, wide: true, burst: 0,
		  note: FIGHTING_NOTE + ' ' + UNMEASURED_NOTE },
		/* Capcom's match ports (as Street Fighter V's), the same on every device */
		{ id: 'sf6', group: 'fighting', label: N_('Street Fighter 6'), proto: 'udp', either: [ '30840-30859', '30870-30879' ], source: _('players'), burst: 0,
		  note: FIGHTING_NOTE },
		{ id: 'smash', group: 'fighting', label: N_('Super Smash Bros. Ultimate'), proto: 'udp', remote: [ '1024-65535' ], unmeasured: true, wide: true, burst: 0,
		  note: FIGHTING_NOTE + ' ' + UNMEASURED_NOTE },
		{ id: 'tekken8', group: 'fighting', label: N_('TEKKEN 8'), proto: 'udp', remote: [ '1024-65535' ], unmeasured: true, wide: true, burst: 0,
		  note: FIGHTING_NOTE + ' ' + UNMEASURED_NOTE },

		/* mobile games, A to Z */
		{ id: 'aov', group: 'mobile', label: N_('Arena of Valor'), proto: 'both', remote: [ '10001-10094', '17000' ], source: _('players') },
		{ id: 'codm', group: 'mobile', label: N_('Call of Duty: Mobile'), proto: 'udp', remote: [ '7500-8000' ], source: 'Activision', official: true, burst: 0 },
		{ id: 'supercell', group: 'mobile', label: N_('Clash Royale / Clash of Clans'), proto: 'both', remote: [ '9330-9340' ], source: _('players') },
		{ id: 'fortnite_m', group: 'mobile', label: N_('Fortnite (mobile)'), proto: 'udp', remote: EPIC_PORTS, source: 'Epic Games', official: true, wide: true, burst: 2 },
		{ id: 'freefire', group: 'mobile', label: N_('Free Fire'), proto: 'udp', remote: [ '10001-10012' ], source: _('players') },
		{ id: 'mlbb', group: 'mobile', label: N_('Mobile Legends: Bang Bang'), proto: 'both', remote: [ '5001', '5003', '9001', '30000-30999' ], source: _('players') },
		{ id: 'pubgm', group: 'mobile', label: N_('PUBG Mobile'), proto: 'udp', remote: [ '10010-20002' ], source: _('players') },
		{ id: 'roblox_m', group: 'mobile', label: N_('Roblox (mobile)'), proto: 'udp', remote: [ '49152-65535' ], source: 'Roblox', official: true, wide: true, note: ROBLOX_NOTE }
	];
	/* the names in the page's language - a game's own name there where it has one
	   (堡垒之夜, フォートナイト), else as it is everywhere. en / enName: the English
	   ones, for the servers files and for zones named before */
	PRESETS.forEach(function(p) {
		p.en = p.label;
		p.label = _(p.label);
		if (p.name) {
			p.enName = p.name;
			p.name = _(p.name);
		}
	});
}
presetTable();
var DEFAULT_PRESET = 'any_udp';

/* "Open for server tests" advice for a game: games like Apex Legends check many
 * data centres before a match and need 2 or more; Call of Duty must stay at 0 */
function burstAdvice(p) {
	if (p && p.burst > 0)
		return nfmt(_('Recommended for %s: %d or more.'), p.name || p.label, p.burst);
	if (p && p.burst === 0)
		return _('Recommended for %s: 0 (off) - do not raise it.').format(p.name || p.label);
	return _('Varies by game: Apex Legends and Fortnite need 2 or more, Call of Duty should stay at 0 (off). Other games: start at 0 and raise it only if logging in or finding matches fails while filtering.');
}

function presetById(id) {
	return PRESETS.filter(function(p) { return p.id === id; })[0] || null;
}

/* PC & console games (fighting games too) are picked together with the device they run on */
function needsPlatform(p) {
	return !!(p && (p.group === 'pc' || p.group === 'fighting'));
}

function platformName(id) {
	var f = PLATFORMS.filter(function(x) { return x[0] === id; })[0];
	return f ? f[1] : '';
}

/* the preset as it is on one platform: its own ports there, when the game has them */
function presetOn(p, platform) {
	if (!p || !p.platforms || !p.platforms[platform])
		return p;
	var q = {};
	Object.keys(p).forEach(function(k) { q[k] = p[k]; });
	q.remote = p.platforms[platform];
	q.either = null;
	q.wide = false;
	q.official = false;
	q.source = _('players\' routers on %s').format(platformName(platform));
	/* (a peer-to-peer game says so on every device type) */
	q.note = p.group === 'fighting' ? FIGHTING_NOTE : '';
	return q;
}

function optList(v) {
	return Array.isArray(v) ? v.map(String) : (v != null && v !== '' ? [ String(v) ] : []);
}

/* A zone's devices with their types, in the zone's order: [ { dev, type } ] - a
   device's own type ("device_type": "<device>=<type>", for one that differs
   from the zone's), else the zone's (platform); '' when none is known */
function zoneDevices(sec) {
	var own = {};
	sec = sec || {};
	optList(sec.device_type).forEach(function(e) {
		var i = e.indexOf('=');
		if (i > 0)
			own[e.slice(0, i)] = e.slice(i + 1);
	});
	return optList(sec.device).map(function(d) {
		var t = own.hasOwnProperty(d) ? own[d] : (sec.platform || '');
		return { dev: d, type: platformName(t) ? t : '' };
	});
}

/* The ports one device type of a zone is filtered on: { either, list, own } -
   the type's own (remote_port_<type> / port_<type>: the router uses them for
   that type's devices), else the zone's */
function typePorts(sec, type) {
	sec = sec || {};
	if (type && type !== sec.platform) {
		var r = optList(sec['remote_port_' + type]), p = optList(sec['port_' + type]);
		if (r.length || p.length || optList(sec['local_port_' + type]).length)
			return { either: !!p.length, list: p.length ? p : r, own: true };
	}
	var p0 = optList(sec.port);
	return { either: !!p0.length, list: p0.length ? p0 : optList(sec.remote_port), own: false };
}

/* the ports a preset game uses on a device type: { either, list } */
function presetPorts(p, type) {
	var q = presetOn(p, type);
	return { either: !!q.either, list: (q.either || q.remote || []).slice() };
}

function samePorts(a, b) {
	return !!a && !!b && a.either === b.either && a.list.slice().sort().join(' ') === b.list.slice().sort().join(' ');
}

/* The ports a device type is filtered on in a zone: { either, list }. A type
   the zone has devices of: its own ports, else the zone's - as the router
   filters it (maybe narrowed with Ports…). A type the zone has no device of
   yet: the game's ports on that type - or the zone's, when that is the type
   the zone's ports are for or the game uses the same ports on every device
   type. first: the type the zone's ports are for when the zone names none. */
function zoneTypePorts(sec, preset, type, first) {
	var own = typePorts(sec, type), cur = (sec || {}).platform || first || '';
	if (own.own || !type || type === cur || !preset || !preset.platforms || zoneTypes(sec).indexOf(type) >= 0)
		return { either: own.either, list: own.list };
	return presetPorts(preset, type);
}

function portsText(p) {
	return (p.either ? _('Ports (either side)') : _('Server ports')) + ': ' + (p.list.length ? p.list.join(', ') : _('none'));
}

/* [ 'tcp/7791', 'udp/9999' ] -> "TCP 7791, UDP 9999" */
function portNames(list) {
	return list.map(function(p) { return p.toUpperCase().replace('/', ' '); }).join(', ');
}

/* a field for a list of ports that shows all of them: it grows with its lines */
function portsArea(cls) {
	var ta = E('textarea', { 'class': 'cbi-input-textarea lf-ports-area ' + cls, 'rows': 1, 'spellcheck': 'false', 'autocapitalize': 'off', 'autocomplete': 'off' });
	ta.lfGrow = function() {
		if (!ta.offsetParent)
			return;
		ta.style.height = 'auto';
		ta.style.height = (ta.scrollHeight + 2) + 'px';
	};
	ta.addEventListener('input', ta.lfGrow);
	return ta;
}

/* The device types in use in a zone, each once, in the order of their devices */
function zoneTypes(sec) {
	var seen = {};
	return zoneDevices(sec).map(function(d) { return d.type; }).filter(function(t) {
		return t && !seen[t] && (seen[t] = true);
	});
}

/* Stage a zone's devices and their types: devs [ { dev, type } ] in order, ports
   { <type>: { either, list } } for each type in use. The first device's type
   is the zone's (platform): its ports are the zone's own. Another type gets
   ports of its own only where they differ - the router then filters that
   type's devices on those. typed false (a game that is not a PC & console
   game): no types. */
function setZoneDevices(uciApi, zone, devs, ports, typed) {
	var main = typed && devs.length ? devs[0].type : '';
	uciApi.set('lobbyfence', zone, 'device', devs.map(function(d) { return d.dev; }));
	PLATFORMS.forEach(function(x) {
		[ 'remote_port_', 'port_', 'local_port_' ].forEach(function(o) { uciApi.unset('lobbyfence', zone, o + x[0]); });
	});
	if (!main) {
		uciApi.unset('lobbyfence', zone, 'device_type');
		if (!typed)
			uciApi.unset('lobbyfence', zone, 'platform');
		return;
	}
	uciApi.set('lobbyfence', zone, 'platform', main);
	var own = devs.filter(function(d) { return d.type && d.type !== main; }).map(function(d) { return d.dev + '=' + d.type; });
	if (own.length)
		uciApi.set('lobbyfence', zone, 'device_type', own);
	else
		uciApi.unset('lobbyfence', zone, 'device_type');
	var mp = ports[main];
	if (mp && mp.list.length) {
		uciApi.set('lobbyfence', zone, mp.either ? 'port' : 'remote_port', mp.list);
		uciApi.unset('lobbyfence', zone, mp.either ? 'remote_port' : 'port');
	}
	devs.forEach(function(d) {
		var tp = ports[d.type];
		if (d.type && d.type !== main && tp && tp.list.length && !samePorts(tp, mp) &&
		    uciApi.get('lobbyfence', zone, (tp.either ? 'port_' : 'remote_port_') + d.type) == null)
			uciApi.set('lobbyfence', zone, (tp.either ? 'port_' : 'remote_port_') + d.type, tp.list);
	});
}

/* PC, then the consoles in their own group */
function platformSelect(cls) {
	function opt(x) { return E('option', { 'value': x[0] }, x[1]); }
	return pageList(E('select', { 'class': 'cbi-input-select ' + cls, 'style': 'width:100%' },
		[ E('option', { 'value': '' }, _('Choose the device type…')) ]
			.concat(PLATFORMS.filter(function(x) { return !x[2]; }).map(opt))
			.concat([ E('optgroup', { 'label': _('Consoles') }, PLATFORMS.filter(function(x) { return x[2]; }).map(opt)) ])));
}

/* the protocol a zone filters */
function protoSelect(cls) {
	return pageList(E('select', { 'class': 'cbi-input-select' + (cls ? ' ' + cls : '') }, [
		E('option', { 'value': 'udp' }, 'UDP'),
		E('option', { 'value': 'tcp' }, 'TCP'),
		E('option', { 'value': 'both' }, _('UDP and TCP'))
	]));
}

/* the games, grouped: Any game, PC & console, Mobile - a game that had another
   name before with that one too: Overwatch (Overwatch 2) */
function gameSelect(cls) {
	return pageList(E('select', { 'class': 'cbi-input-select' + (cls ? ' ' + cls : ''), 'style': 'width:100%' },
		PRESET_GROUPS.map(function(g) {
			return E('optgroup', { 'label': g[1] }, PRESETS.filter(function(p) { return p.group === g[0]; }).map(function(p) {
				return E('option', { 'value': p.id }, p.label + (p.aka ? ' (' + p.aka[0] + ')' : ''));
			}));
		})));
}

/* ------------------------------------------------ long drop-down lists */

/*
 * Drop-down lists open in the page instead of as the browser's own list, so
 * they all look alike - and a long one (the games) no longer runs over the
 * side panel and the browser's tabs, as the browser's own list does on a Mac
 * (as tall as all its entries, with scroll arrows at the top of the screen).
 * This one opens under the field (over it when there is more room there),
 * stays inside the window and scrolls. The <select> stays the real field -
 * its value, "change" and type-to-find work as before. Phones and tablets
 * keep their own picker, made for the screen.
 */
var pageListSeq = 0;

function pageList(sel) {
	var box = null, rows = [], active = -1, typed = '', typedAt = 0, watch = null;

	function entries() {
		var out = [];
		Array.prototype.forEach.call(sel.children, function(c) {
			if (c.tagName === 'OPTGROUP') {
				out.push({ head: c.label });
				Array.prototype.forEach.call(c.children, function(o) {
					if (o.tagName === 'OPTION' && !o.hidden)
						out.push({ opt: o });
				});
			}
			else if (c.tagName === 'OPTION' && !c.hidden)
				out.push({ opt: c });
		});
		return out;
	}

	/* a mouse or touchpad (not a phone's or tablet's touch screen) */
	function wanted() {
		var fine = false;
		try { fine = window.matchMedia('(pointer: fine)').matches; } catch (e) {}
		return fine && !sel.disabled && !sel.multiple && !(sel.size > 1);
	}

	function opaque(c) {
		var m = /^rgba?\(([^)]+)\)$/.exec(c || '');
		return !!m && (m[1].split(',').length < 4 || +m[1].split(',')[3] >= 0.99);
	}

	/* the list's colour: the first solid one behind the field - or, with
	   nothing solid, dark under light text and light under dark text */
	function backdrop(text) {
		for (var n = sel; n && n.nodeType === 1; n = n.parentNode)
			if (opaque(window.getComputedStyle(n).backgroundColor))
				return window.getComputedStyle(n).backgroundColor;
		var m = /(\d+)\D+(\d+)\D+(\d+)/.exec(text || '');
		return m && +m[1] + +m[2] + +m[3] > 384 ? '#202124' : '#ffffff';
	}

	function usable(i) { return !!rows[i] && !rows[i].opt.disabled; }

	function mark(i, centre) {
		if (!usable(i))
			return;
		if (rows[active])
			rows[active].el.classList.remove('lf-pl-on');
		active = i;
		var el = rows[i].el, top = el.offsetTop, h = el.offsetHeight;
		el.classList.add('lf-pl-on');
		sel.setAttribute('aria-activedescendant', el.id);
		if (centre)
			box.scrollTop = top - (box.clientHeight - h) / 2;
		else if (top < box.scrollTop)
			box.scrollTop = top;
		else if (top + h > box.scrollTop + box.clientHeight)
			box.scrollTop = top + h - box.clientHeight;
	}

	/* n entries down (up when negative) from `from`, past disabled ones, stopping at the ends */
	function step(n, from) {
		var i = from != null ? from : active, dir = n > 0 ? 1 : -1, left = Math.abs(n), last = -1;
		while (left > 0) {
			i += dir;
			if (i < 0 || i >= rows.length)
				break;
			if (usable(i)) {
				last = i;
				left--;
			}
		}
		if (last >= 0)
			mark(last, false);
	}

	/* type-to-find: the next entry starting with what was typed (one letter again and again: the next one with it) */
	function find(ch) {
		var now = Date.now();
		typed = (now - typedAt < 800 ? typed : '') + ch.toLowerCase();
		typedAt = now;
		var same = typed.split('').every(function(c) { return c === typed[0]; });
		var q = same ? typed[0] : typed, start = same ? active + 1 : Math.max(active, 0);
		for (var n = 0; n < rows.length; n++) {
			var i = (start + n) % rows.length;
			if (usable(i) && rows[i].el.textContent.toLowerCase().indexOf(q) === 0)
				return mark(i, false);
		}
	}

	function pick(i) {
		var o = usable(i) ? rows[i].opt : null;
		close(true);
		if (o && sel.value !== o.value) {
			sel.value = o.value;
			[ 'input', 'change' ].forEach(function(t) { sel.dispatchEvent(new Event(t, { 'bubbles': true })); });
		}
	}

	/* under the field, or over it when there is more room there - always inside the window */
	function place() {
		var r = sel.getBoundingClientRect(), m = 8, gap = 3;
		var vw = window.innerWidth || document.documentElement.clientWidth, vh = window.innerHeight || document.documentElement.clientHeight;
		box.style.maxHeight = 'none';
		box.style.left = box.style.top = '0px';
		/* as wide as its longest line needs, the field's width at least: a narrow
		   field (a device type next to a device) must not cut its choices off */
		box.style.width = 'max-content';
		var w = Math.min(Math.max(r.width, 180, Math.ceil(box.getBoundingClientRect().width) + 1), vw - 2 * m);
		box.style.width = w + 'px';
		/* where 0,0 ends up: the list's frame of reference (the page, or a dialog layer) */
		var o = box.getBoundingClientRect(), natural = box.offsetHeight, edge = box.offsetWidth - box.clientWidth;
		var below = vh - r.bottom - gap - m, above = r.top - gap - m;
		var down = below >= Math.min(natural, 240) || below >= above;
		var h = Math.min(natural, Math.max(Math.min(480, Math.round(vh * 0.6)), 160), Math.max(down ? below : above, Math.min(120, vh - 2 * m)));
		var x = Math.min(Math.max(m, r.left), vw - w - m);
		var y = Math.max(m, Math.min(down ? r.bottom + gap : r.top - gap - h, vh - m - h));
		box.style.maxHeight = h + 'px';
		/* (a list that scrolls: room for its scrollbar next to the lines) */
		var bar = box.offsetWidth - box.clientWidth - edge;
		if (bar > 0) {
			w = Math.min(w + bar, vw - 2 * m);
			box.style.width = w + 'px';
			x = Math.min(Math.max(m, r.left), vw - w - m);
		}
		box.style.left = Math.round(x - o.left) + 'px';
		box.style.top = Math.round(y - o.top) + 'px';
	}

	function closeIt() { close(false); }
	function outside(ev) { if (box && !box.contains(ev.target) && ev.target !== sel) close(false); }
	/* the page, or something holding the field, scrolled: the field moved away from the list */
	function scrolled(ev) {
		var t = ev.target;
		if (box && t !== box && (t === document || t === document.documentElement || (t.contains && t.contains(sel))))
			close(false);
	}

	function close(refocus) {
		if (!box)
			return;
		var b = box;
		box = null;
		rows = [];
		active = -1;
		window.clearInterval(watch);
		if (b.parentNode)
			b.parentNode.removeChild(b);
		sel.removeAttribute('aria-activedescendant');
		sel.setAttribute('aria-expanded', 'false');
		document.removeEventListener('mousedown', outside, true);
		document.removeEventListener('scroll', scrolled, true);
		window.removeEventListener('resize', closeIt);
		window.removeEventListener('blur', closeIt);
		if (refocus && document.body.contains(sel))
			sel.focus();
	}

	function open() {
		Array.prototype.forEach.call(document.querySelectorAll('.lf-pagelist'), function(b) { b.parentNode.removeChild(b); });
		var cs = window.getComputedStyle(sel), id = 'lf-pl-' + (++pageListSeq), current = -1;
		/* a press in the list keeps the focus on the field */
		box = E('div', { 'class': 'lf-pagelist', 'id': id, 'role': 'listbox', 'mousedown': function(ev) { ev.preventDefault(); } });
		rows = [];
		entries().forEach(function(e) {
			if (!e.opt) {
				box.appendChild(E('div', { 'class': 'lf-pl-head', 'role': 'presentation' }, e.head));
				return;
			}
			var i = rows.length, o = e.opt;
			var el = E('div', {
				'class': 'lf-pl-opt' + (o.disabled ? ' lf-pl-off' : ''), 'id': id + '-' + i, 'role': 'option',
				'aria-selected': o.selected ? 'true' : 'false',
				'click': function() { pick(i); },
				'mousemove': function() { if (active !== i) mark(i, false); }
			}, o.textContent);
			if (o.selected)
				current = i;
			rows.push({ el: el, opt: o });
			box.appendChild(el);
		});
		box.style.color = cs.color;
		box.style.background = backdrop(cs.color);
		box.style.fontFamily = cs.fontFamily;
		box.style.fontSize = cs.fontSize;
		if (opaque(cs.borderTopColor) && cs.borderTopStyle !== 'none' && parseFloat(cs.borderTopWidth) > 0)
			box.style.borderColor = cs.borderTopColor;
		/* in the dialog's layer when the field is in a dialog */
		(sel.closest('#modal_overlay') || document.body).appendChild(box);
		place();
		sel.setAttribute('aria-expanded', 'true');
		sel.setAttribute('aria-controls', id);
		if (current >= 0)
			mark(current, true);
		else
			step(1, -1);
		document.addEventListener('mousedown', outside, true);
		document.addEventListener('scroll', scrolled, true);
		window.addEventListener('resize', closeIt);
		window.addEventListener('blur', closeIt);
		/* the field went away (its dialog closed) or was hidden: so does the list */
		watch = window.setInterval(function() {
			if (!document.body.contains(sel) || !sel.offsetParent)
				close(false);
		}, 400);
	}

	sel.setAttribute('aria-haspopup', 'listbox');
	sel.setAttribute('aria-expanded', 'false');
	sel.addEventListener('mousedown', function(ev) {
		if (ev.button !== 0 || !(box || wanted()))
			return;
		ev.preventDefault();      /* no browser list */
		if (box)
			return close(true);
		sel.focus();
		open();
	});
	sel.addEventListener('keydown', function(ev) {
		var k = ev.key;
		if (!box) {
			if (!ev.ctrlKey && !ev.metaKey && (k === ' ' || k === 'Enter' || k === 'F4' || k === 'ArrowDown' || k === 'ArrowUp') && wanted()) {
				ev.preventDefault();
				open();
			}
			return;
		}
		if (k === 'ArrowDown') step(1);
		else if (k === 'ArrowUp') step(-1);
		else if (k === 'PageDown') step(8);
		else if (k === 'PageUp') step(-8);
		else if (k === 'Home') step(1, -1);
		else if (k === 'End') step(-1, rows.length);
		else if (k === 'Enter' || (k === ' ' && !(typed && Date.now() - typedAt < 800))) pick(active);
		else if (k === 'Escape') close(true);      /* the list only - not the dialog */
		else if (k === 'Tab') return close(false);
		else if (k.length === 1 && !ev.altKey && !ev.ctrlKey && !ev.metaKey) find(k);
		else return;
		ev.preventDefault();
		ev.stopPropagation();
	});
	sel.addEventListener('blur', closeIt);
	return sel;
}

function presetSummary(p) {
	var ports = (p.remote || p.either || []).join(', ');
	var proto = p.proto === 'both' ? 'UDP/TCP' : p.proto.toUpperCase();
	if (p.custom)
		return p.note;
	var where = p.either ? _('on either side') : _('server side');
	var src = p.source ? (p.official ? _('published by %s').format(p.source) : _('reported by %s - may be incomplete').format(p.source))
		: (p.unmeasured ? _('match ports not known yet') : '');
	return [ proto + ' ' + ports + ' (' + where + ')', p.tcp ? _('over TCP too: %s').format(p.tcp.join(', ')) : '', src, p.wide ? _('wide port range') : '', p.note || '', p.more || '' ]
		.filter(function(x) { return x; }).join(' · ');
}

/* ---------------------------------------------------- zone creation */

/* what went wrong, for a notice (newer LuCI versions add where in its code it was, on lines of their own) */
function errText(err) {
	return String(err && err.message || err).replace(/\s*\n\s*at [\s\S]*$/, '');
}

/* a window's Cancel / Close: Escape presses it too (onWindowKey) */
function leaveButton(label, click) {
	return E('button', { 'class': 'cbi-button', 'data-modal-cancel': '1', 'click': click || ui.hideModal }, label);
}

function isMac(s) {
	return /^[0-9a-f]{2}([:-][0-9a-f]{2}){5}$/i.test(String(s || '').trim());
}

function validDevice(s) {
	return isMac(s) || validAddress(s);
}

function validAddress(s) {
	var m = String(s || '').trim().match(/^([^/]+)(?:\/(\d{1,3}))?$/);
	if (!m)
		return false;
	var a = m[1], pre = m[2] != null ? +m[2] : 1;
	var v4 = a.split('.');
	/* (no "/0", everything: a firewall's list can't hold it) */
	if (v4.length === 4 && v4.every(function(o) { return /^\d{1,3}$/.test(o) && +o <= 255; }))
		return pre >= 1 && pre <= 32;
	if (validV6(a))
		return pre >= 1 && pre <= 128;
	return false;
}

/* IPv6: 8 groups of 1-4 hex digits, "::" at most once, optional IPv4 tail */
function validV6(a) {
	if (!/^[0-9a-fA-F:.]+$/.test(a) || a.indexOf(':') < 0 || a.length > 45)
		return false;
	var dbl = (a.match(/::/g) || []).length;
	if (dbl > 1 || /:::/.test(a))
		return false;
	var parts = a.split(':'), groups = 0, ok = true;
	parts.forEach(function(p, i) {
		if (p === '')
			return;
		if (i === parts.length - 1 && p.indexOf('.') >= 0) {
			var o = p.split('.');
			ok = ok && o.length === 4 && o.every(function(x) { return /^\d{1,3}$/.test(x) && +x <= 255; });
			groups += 2;
		}
		else {
			ok = ok && /^[0-9a-fA-F]{1,4}$/.test(p);
			groups++;
		}
	});
	if (!dbl && (/^:/.test(a) || /:$/.test(a)))
		return false;
	return ok && (dbl ? groups < 8 : groups === 8);
}

function parsePorts(s) {
	var out = [], bad = false;
	String(s || '').split(/[\s,;]+/).forEach(function(t) {
		if (!t)
			return;
		var m = t.match(/^(\d{1,5})(?:-(\d{1,5}))?$/);
		var a = m ? +m[1] : 0, b = m ? (m[2] != null ? +m[2] : a) : 0;
		if (!m || a < 1 || b > 65535 || b < a)
			bad = true;
		else
			out.push(t);
	});
	return bad ? null : out;
}

/* a zone's port list (a list option, or one string) -> [ [low, high], ... ]; bad entries left out */
function portRanges(v) {
	return [].concat(v || []).join(' ').split(/[\s,;]+/).map(function(t) {
		var m = t.match(/^(\d{1,5})(?:-(\d{1,5}))?$/), a = m ? +m[1] : 0, b = m ? (m[2] != null ? +m[2] : a) : 0;
		return (m && a >= 1 && b <= 65535 && a <= b) ? [ a, b ] : null;
	}).filter(Boolean);
}

/* ranges as text, sorted, with the ones that touch or overlap joined: "26500-26599, 27000" */
function rangesText(ranges) {
	var out = [];
	ranges.slice().sort(function(a, b) { return a[0] - b[0]; }).forEach(function(r) {
		var l = out[out.length - 1];
		if (l && r[0] <= l[1] + 1) l[1] = Math.max(l[1], r[1]);
		else out.push([ r[0], r[1] ]);
	});
	return out.map(function(r) { return r[0] === r[1] ? String(r[0]) : r[0] + '-' + r[1]; }).join(', ');
}
/* the parts of these ranges that the others leave: 9000-9199 without 9100-9199 -> 9000-9099 */
function rangesWithout(ranges, others) {
	others.forEach(function(o) {
		var left = [];
		ranges.forEach(function(r) {
			if (o[1] < r[0] || o[0] > r[1])
				return left.push(r);
			if (o[0] > r[0]) left.push([ r[0], o[0] - 1 ]);
			if (o[1] < r[1]) left.push([ o[1] + 1, r[1] ]);
		});
		ranges = left;
	});
	return ranges;
}
/* About how many minutes the router watched a game being played on these ports: a port with
   real game traffic (50+ packets in one pass), pass by pass - at most the time from the
   first to the last one, as a game can use two ports at once. (rows: see openPortsSeen) */
function playedMinutes(rows, ranges, interval) {
	var passes = 0, first = Infinity, last = 0;
	rows.forEach(function(r) {
		if (r.peak < 50 || !inRanges(r.port, ranges)) return;
		passes += r.passes;
		first = Math.min(first, r.first);
		last = Math.max(last, r.last);
	});
	return passes ? Math.floor(Math.min(passes * interval, last - first + interval) / 60) : 0;
}
/* What "Share these ports" sends to LobbyFence's form, in English: the game, the kind of
   device, the ports and how much they were used, and how many addresses the map has in how
   many places (players or servers? see seenOnMap). No names, no addresses, no times. */
function portsShareText(o) {
	var kinds = { pc: 'PC', ps: 'PlayStation', xbox: 'Xbox', 'switch': 'Nintendo Switch', mobile: 'Mobile' };
	var rows = o.rows.slice().sort(function(a, b) { return b.total - a.total || a.port - b.port; });
	/* (o.tcp: the server ports a zone for UDP filters over TCP too) */
	function within(r) { return inRanges(r.port, o.tcp && r.proto === 'tcp' ? o.tcp : o.ranges); }
	function used(inside, most) {
		return rows.filter(function(r) { return within(r) === inside; }).slice(0, most).map(function(r) {
			return (inside ? '+ ' : '- ') + r.proto + '/' + r.port + ' ' + [ r.total, r.peak, r.passes, r.servers ].join(' ');
		});
	}
	var m = o.map;
	return [ 'lobbyfence-ports 1',
		'game: ' + oneLine(o.game),
		'device: ' + o.types.map(function(t) { return kinds[t]; }).filter(Boolean).join(' + '),
		'ports: ' + ({ tcp: 'TCP', both: 'UDP + TCP' }[o.proto] || 'UDP') + ' ' + rangesText(o.ranges) +
			(o.tcp && o.tcp.length ? ' + TCP ' + rangesText(o.tcp) : '') +
			' (' + (rangesSize(o.ranges) + rangesSize(o.tcp || [])) + ' in all, ' + rows.filter(within).length + ' seen in use)',
		'tested: ' + (o.tested ? 'in at least 10 full matches, only game servers showed up (ticked by the sender)' : 'not yet'),
		'watched: about ' + o.minutes + ' min of play on them',
		'map, last day of play: ' + m.n + ' addresses in ' + m.places + ' places - ' + m.known + ' in known data centres (' + m.relays + ' Steam relays), ' +
			m.other + ' elsewhere in ' + m.otherPlaces + ' places',
		'seen (+ in these ports, - outside): port, packets, most in one pass, passes, servers at once'
	].concat(used(true, 30), used(false, 12), [ o.version ]).join('\n');
}
function oneLine(t) {
	return String(t || '').replace(/[\x00-\x1f\x7f]+/g, ' ').replace(/\s+/g, ' ').trim().slice(0, 60);
}
function inRanges(port, ranges) {
	return ranges.some(function(r) { return port >= r[0] && port <= r[1]; });
}

/* A press on a button lasts a moment, about a tenth of a second. When the part of the page
   the button is on is drawn anew by itself in that moment, the browser sees the release on
   another button, and the click is lost. So such a redraw waits while something in that part
   is held down (whenReleased): until the click is done, 3 s at most. */
var pressedOn = null, pressEnds = null, waitingDraws = [];
function pressOver() {
	var waiting = waitingDraws;
	window.clearTimeout(pressEnds);
	pressedOn = null;
	waitingDraws = [];
	waiting.forEach(function(w) {
		try { w.draw(); }
		catch (e) { console.error('LobbyFence: drawing the ' + w.name + ' after a press:', e); }
	});
}
function pressEnding(ms) {
	window.clearTimeout(pressEnds);
	pressEnds = window.setTimeout(pressOver, ms);
}
function watchPresses() {
	function on(type, fn) { document.addEventListener(type, fn, { capture: true, passive: true }); }
	on('pointerdown', function(ev) { pressedOn = ev.target; pressEnding(3000); });
	/* the click comes with the release - from a touch screen a little later */
	on('pointerup', function(ev) { if (pressedOn) pressEnding(ev.pointerType === 'mouse' ? 50 : 400); });
	on('pointercancel', function() { if (pressedOn) pressEnding(0); });
	on('click', function() { if (pressedOn) pressEnding(0); });
}
/* draw() at once, or when the press in that part of the page (node) is over. Asked again
   meanwhile, under the same name: drawn once. */
function whenReleased(node, name, draw) {
	if (!pressedOn || !node || !node.contains(pressedOn)) {
		draw();
		return;
	}
	waitingDraws = waitingDraws.filter(function(w) { return w.name !== name; });
	waitingDraws.push({ name: name, draw: draw });
}

/* settings as a text, to tell whether two copies say the same (in whatever order they are listed) */
function settingsText(sections) {
	return sections.map(function(s) {
		return JSON.stringify(Object.keys(s).filter(function(k) {
			return k.charAt(0) !== '.' || k === '.name' || k === '.type';
		}).sort().map(function(k) { return [ k, s[k] ]; }));
	}).sort().join('\n');
}

/* how many ports the ranges cover (overlaps counted once) */
function rangesSize(ranges) {
	var n = 0, end = 0;
	ranges.slice().sort(function(a, b) { return a[0] - b[0]; }).forEach(function(r) {
		var lo = Math.max(r[0], end + 1);
		if (r[1] >= lo) {
			n += r[1] - lo + 1;
			end = r[1];
		}
	});
	return n;
}

/* the New zone dialog's device list: the entry that opens the address field */
var DEVICE_MANUAL = '#manual';

function sectionName(label, existing) {
	var base = String(label || '').toLowerCase().replace(/[^a-z0-9]+/g, '_').replace(/^_+|_+$/g, '').slice(0, ZONE_ID_MAX);
	if (!/^[a-z]/.test(base))
		base = ('zone' + (base ? '_' + base : '')).slice(0, ZONE_ID_MAX).replace(/_+$/, '');
	var name = base, i = 2;
	while (existing.indexOf(name) >= 0)
		name = base + '_' + (i++);
	return name;
}

/* What a game brings along besides its ports: its own services that are always allowed
   (Call of Duty's matchmaking) in a zone's "Always allow" - the old game's go, the new
   game's come, the zone's own entries stay -, the server ports it is filtered on over TCP
   too, and whether relays are blocked (Marvel Rivals): those two are always the game's.
   (A zone made before this: the router adds them once - game_allow in its main script,
   which has its own copy of the list) */
function setGameAllow(uciApi, zone, oldId, p) {
	/* Editing the current game's ports must not restore an entry the player removed. */
	if (p && p.id === oldId)
		return;
	if (p && p.relays)
		uciApi.set('lobbyfence', zone, 'block_relays', '1');
	else if (uciApi.get('lobbyfence', zone, 'block_relays') != null)
		uciApi.unset('lobbyfence', zone, 'block_relays');
	[ [ 'allow', 'allow_ip' ], [ 'tcp', 'tcp_port' ] ].forEach(function(k) {
		var now = optList(uciApi.get('lobbyfence', zone, k[1])), add = (p && p[k[0]]) || [];
		var drop = ((presetById(oldId) || {})[k[0]] || []).filter(function(a) { return add.indexOf(a) < 0; });
		var next = k[0] === 'tcp' ? [] : now.filter(function(a) { return drop.indexOf(a) < 0; });
		add.forEach(function(a) { if (next.indexOf(a) < 0) next.push(a); });
		if (next.join(' ') === now.join(' '))
			return;
		if (next.length)
			uciApi.set('lobbyfence', zone, k[1], next);
		else
			uciApi.unset('lobbyfence', zone, k[1]);
	});
}

/* stage a new zone (and switch LobbyFence on) in the uci changeset */
function createZone(uciApi, v) {
	var existing = uciApi.sections('lobbyfence').map(function(s) { return s['.name']; });
	var name = sectionName(v.label, existing);

	uciApi.add('lobbyfence', 'zone', name);
	uciApi.set('lobbyfence', name, 'enabled', '1');
	uciApi.set('lobbyfence', name, 'label', v.label || name);
	uciApi.set('lobbyfence', name, 'mode', v.mode || 'enforce');
	uciApi.set('lobbyfence', name, 'strict', v.strict == null ? '1' : (v.strict ? '1' : '0'));
	uciApi.set('lobbyfence', name, 'device', [ isMac(v.device) ? v.device.trim().toLowerCase().replace(/-/g, ':') : v.device.trim() ]);
	uciApi.set('lobbyfence', name, 'proto', v.proto || 'udp');
	if (v.remotePorts && v.remotePorts.length)
		uciApi.set('lobbyfence', name, 'remote_port', v.remotePorts);
	if (v.eitherPorts && v.eitherPorts.length)
		uciApi.set('lobbyfence', name, 'port', v.eitherPorts);
	if (v.localPorts && v.localPorts.length)
		uciApi.set('lobbyfence', name, 'local_port', v.localPorts);
	uciApi.set('lobbyfence', name, 'expire_days', '30');
	if (v.game) {
		uciApi.set('lobbyfence', name, 'game', v.game);
		setGameAllow(uciApi, name, '', presetById(v.game));
	}
	if (v.platform)
		uciApi.set('lobbyfence', name, 'platform', v.platform);
	if (v.burst != null) {
		uciApi.set('lobbyfence', name, 'burst_servers', String(v.burst));
		uciApi.set('lobbyfence', name, 'burst_open', String(v.burstOpen || 20));
	}

	if (!uciApi.get('lobbyfence', 'globals'))
		uciApi.add('lobbyfence', 'globals', 'globals');
	uciApi.set('lobbyfence', 'globals', 'enabled', '1');
	return name;
}

/* ------------------------------------------------------------ polygons */

/* Web-Mercator y; the router uses the same formula (lobbyfence.awk) */
function mercY(lat) {
	var la = toRad(Math.max(-85.05, Math.min(85.05, lat)));
	return Math.log((1 + Math.sin(la)) / Math.cos(la));
}

/* keep longitudes continuous so a polygon may cross the antimeridian */
function normalizePolygon(pts) {
	var out = [], prev = null;
	pts.forEach(function(p) {
		var lon = prev === null ? wrapLon(p[0]) : p[0];
		if (prev !== null) {
			while (lon - prev > 180) lon -= 360;
			while (lon - prev < -180) lon += 360;
		}
		prev = lon;
		out.push([ lon, Math.max(-85, Math.min(85, p[1])) ]);
	});
	return out;
}

/* pts: [[lon, lat], ...]; even-odd test on the Mercator plane, any 360° copy */
function inPolygon(pts, lat, lon) {
	var y = mercY(lat), n = pts.length, c, i, j, x, inside;
	for (c = -1; c <= 1; c++) {
		x = lon + 360 * c;
		inside = false;
		for (i = 0, j = n - 1; i < n; j = i++) {
			var yi = mercY(pts[i][1]), yj = mercY(pts[j][1]);
			if ((yi > y) !== (yj > y) && x < (pts[j][0] - pts[i][0]) * (y - yi) / (yj - yi) + pts[i][0])
				inside = !inside;
		}
		if (inside)
			return true;
	}
	return false;
}

/* ------------------------------------------------- straight edges */

function mercDeg(lat) { return toDeg(mercY(lat)); }
function invMercDeg(y) { return toDeg(2 * Math.atan(Math.exp(toRad(y))) - Math.PI / 2); }

/* 'h' = along a parallel, 'v' = along a meridian, '' = diagonal - as seen on the map */
function edgeKind(a, b, tol) {
	var dx = b[0] - a[0], dy = mercDeg(b[1]) - mercDeg(a[1]), ang;
	if (!dx && !dy)
		return '';
	ang = toDeg(Math.atan2(Math.abs(dy), Math.abs(dx)));
	return ang <= tol ? 'h' : ang >= 90 - tol ? 'v' : '';
}

function samePoint(a, b) {
	return !!a && Math.abs(a[0] - b[0]) < 1e-9 && Math.abs(a[1] - b[1]) < 1e-9;
}

/* exactly straight already? */
function alignedKind(a, b) {
	if (Math.abs(a[1] - b[1]) < 1e-7) return 'h';
	if (Math.abs(a[0] - b[0]) < 1e-7) return 'v';
	return '';
}

function mercArea(pts) {
	var a = 0, n = pts.length, i, j;
	for (i = 0, j = n - 1; i < n; j = i++)
		a += (pts[j][0] + pts[i][0]) * (mercDeg(pts[j][1]) - mercDeg(pts[i][1]));
	return Math.abs(a / 2);
}

/* Align: make EVERY edge straight - each one becomes horizontal or vertical,
 * whichever it is closer to (corners joined by such an edge share one latitude /
 * longitude, the average). A hand-drawn four-corner shape becomes an exact
 * rectangle; an L or a U keeps its outline with square corners. If snapping
 * every edge would fold or flatten the shape (a triangle, a diamond ...), the
 * result is the rectangle around it instead. */
function straightenPolygon(pts, tol) {
	var n = pts.length, px = [], py = [], i, j, k, sx = {}, sy = {}, cx = {}, cy = {}, out, t = tol == null ? 45 : tol;
	if (pts.every(function(p, i) { return alignedKind(p, pts[(i + 1) % n]); }))
		return pts.map(function(p) { return p.slice(); });   /* already straight */
	function find(a, i) { while (a[i] !== i) i = a[i] = a[a[i]]; return i; }
	function union(a, i, j) { a[find(a, i)] = find(a, j); }

	for (i = 0; i < n; i++) { px.push(i); py.push(i); }
	for (i = 0; i < n; i++) {
		j = (i + 1) % n;
		k = edgeKind(pts[i], pts[j], t);
		if (k === 'h') union(py, i, j);
		else if (k === 'v') union(px, i, j);
	}
	for (i = 0; i < n; i++) {
		var gx = find(px, i), gy = find(py, i);
		sx[gx] = (sx[gx] || 0) + pts[i][0]; cx[gx] = (cx[gx] || 0) + 1;
		sy[gy] = (sy[gy] || 0) + mercDeg(pts[i][1]); cy[gy] = (cy[gy] || 0) + 1;
	}
	out = simplifyRect(pts.map(function(p, i) {
		var gx = find(px, i), gy = find(py, i);
		return [ sx[gx] / cx[gx], invMercDeg(sy[gy] / cy[gy]) ];
	}));
	if (tol != null)
		return out.length >= 3 && mercArea(out) >= mercArea(pts) * 0.2 ? out : pts.map(function(p) { return p.slice(); });
	/* every edge straight, nothing folded and most of the area kept - else the surrounding rectangle */
	var ok = out.length >= 4 && out.every(function(p, i) { return alignedKind(p, out[(i + 1) % out.length]); }) &&
		mercArea(out) >= mercArea(pts) * 0.5 && !selfCrossing(out);
	return ok ? out : boundingRect(pts);
}

/* drop repeated corners and corners in the middle of a straight line */
function simplifyRect(pts) {
	var out = pts.slice(), changed = true, i, n, a, b, c;
	while (changed && out.length > 2) {
		changed = false;
		for (i = 0, n = out.length; i < n; i++) {
			a = out[(i + n - 1) % n]; b = out[i]; c = out[(i + 1) % n];
			if (samePoint(a, b) || (alignedKind(a, b) && alignedKind(a, b) === alignedKind(b, c))) {
				out.splice(i, 1);
				changed = true;
				break;
			}
		}
	}
	return out;
}

function boundingRect(pts) {
	var b = ringBounds(pts), w = b[0][0], s = b[0][1], e = b[1][0], nn = b[1][1];
	return [ [ w, s ], [ e, s ], [ e, nn ], [ w, nn ] ];
}

/* does any edge cross a non-neighbouring edge? (on the flat map) */
function selfCrossing(pts) {
	var n = pts.length, i, j;
	function P(p) { return [ p[0], mercDeg(p[1]) ]; }
	function cross(o, a, b) { return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0]); }
	for (i = 0; i < n; i++)
		for (j = i + 2; j < n; j++) {
			if (i === 0 && j === n - 1) continue;
			var a = P(pts[i]), b = P(pts[(i + 1) % n]), c = P(pts[j]), d = P(pts[(j + 1) % n]);
			if (cross(a, b, c) * cross(a, b, d) < 0 && cross(c, d, a) * cross(c, d, b) < 0)
				return true;
		}
	return false;
}

/* uci: "lat,lon;lat,lon;..." per polygon */
function parsePolygons(list) {
	var out = [];
	L.toArray(list).forEach(function(item) {
		var pts = [], ok = true;
		String(item).split(';').forEach(function(v) {
			var q = v.split(','), lat = +q[0], lon = +q[1];
			if (q.length !== 2 || !isFinite(lat) || !isFinite(lon) || lat < -90 || lat > 90 || lon < -540 || lon > 540)
				ok = false;
			else
				pts.push([ lon, lat ]);
		});
		if (ok && pts.length >= 3)
			out.push(normalizePolygon(pts));
	});
	return out;
}

function formatPolygon(pts) {
	return normalizePolygon(pts).map(function(p) { return p[1].toFixed(4) + ',' + p[0].toFixed(4); }).join(';');
}

function polygonBounds(pts) {
	return ringBounds(pts);
}

/* ------------------------------------------------- address matching */

function v4num(a) {
	var p = String(a).split('.'), n = 0;
	if (p.length !== 4)
		return null;
	for (var i = 0; i < 4; i++) {
		if (!/^\d{1,3}$/.test(p[i]) || +p[i] > 255)
			return null;
		n = n * 256 + (+p[i]);
	}
	return n;
}

function v6groups(a) {
	var m = String(a).match(/^(.*:)(\d+\.\d+\.\d+\.\d+)$/), halves, head, tail, fill, n;
	if (String(a).indexOf(':') < 0)
		return null;
	if (m) {
		n = v4num(m[2]);
		if (n === null)
			return null;
		a = m[1] + Math.floor(n / 65536).toString(16) + ':' + (n % 65536).toString(16);
	}
	halves = String(a).split('::');
	if (halves.length > 2)
		return null;
	head = halves[0] ? halves[0].split(':') : [];
	tail = halves.length === 2 && halves[1] ? halves[1].split(':') : [];
	fill = 8 - head.length - tail.length;
	if (halves.length === 1 ? fill !== 0 : fill < 1)
		return null;
	var all = head.concat(new Array(halves.length === 2 ? fill : 0).fill('0'), tail);
	if (!all.every(function(h) { return /^[0-9a-fA-F]{1,4}$/.test(h); }))
		return null;
	return all.map(function(h) { return parseInt(h, 16); });
}

/* does an allow/block entry (address or subnet) cover this address? */
/* servers on the same spot of the map (about 1 km): one dot - or a few, one on top of
   the other, when their state or your rules differ */
function spotKey(lat, lon) {
	return (+lat).toFixed(2) + ',' + (+lon).toFixed(2);
}

/*
 * A card on the map sits on whole screen pixels. The map library moves it by whole CSS
 * pixels and by half of its own width - on a page zoomed to 80 % or a screen scaled to
 * 125 %, that is a fraction of a real pixel. The browser moves a card as a picture, so
 * after zooming the map its text lay between two pixels, and stayed blurred until the
 * card was opened again.
 */
function sharpCard(pop) {
	var place = pop._update;
	if (typeof place === 'function' && window.DOMMatrixReadOnly)
		pop._update = function() {
			place.apply(pop, arguments);
			var el = pop.getElement(), d = window.devicePixelRatio || 1, m, dx, dy;
			if (!el)
				return;
			m = new window.DOMMatrixReadOnly(window.getComputedStyle(el).transform);
			dx = Math.round(m.m41 * d) / d - m.m41;
			dy = Math.round(m.m42 * d) / d - m.m42;
			if (Math.abs(dx) > 0.001 || Math.abs(dy) > 0.001)
				el.style.transform += ' translate(' + dx.toFixed(4) + 'px,' + dy.toFixed(4) + 'px)';
		};
	return pop;
}

/* sorts addresses as numbers (IPv4 first): 9.0.0.1 before 10.0.0.1 */
function ipOrder(a, b) {
	function key(ip) {
		var p = String(ip).split('.');
		return p.length === 4 ? '4' + p.map(function(x) { return ('00' + x).slice(-3); }).join('.') : '6' + String(ip).toLowerCase();
	}
	var x = key(a), y = key(b);
	return x < y ? -1 : x > y ? 1 : 0;
}

function cidrMatch(entry, ip) {
	var parts = String(entry).split('/'), bits = parts.length > 1 ? +parts[1] : null;
	var a4 = v4num(parts[0]), b4 = v4num(ip), a6, b6, left, i, take, sh;
	if (a4 !== null && b4 !== null) {
		if (bits === null || bits >= 32)
			return a4 === b4;
		var div = Math.pow(2, 32 - bits);
		return Math.floor(a4 / div) === Math.floor(b4 / div);
	}
	a6 = v6groups(parts[0]); b6 = v6groups(ip);
	if (!a6 || !b6)
		return false;
	left = bits === null ? 128 : Math.min(128, bits);
	for (i = 0; i < 8 && left > 0; i++) {
		take = Math.min(16, left);
		sh = 16 - take;
		if ((a6[i] >> sh) !== (b6[i] >> sh))
			return false;
		left -= take;
	}
	return true;
}

function inList(list, ip) {
	return (list || []).some(function(e) { return cidrMatch(e, ip); });
}

/* devices on the LAN with all their addresses: the router's own list
 * ("lobbyfence devices": DHCP leases, ARP, IPv6 neighbours) merged with LuCI's host hints */
function loadDevices(hintsOnly) {
	return Promise.all([
		hintsOnly ? null : L.resolveDefault(fs.exec('/usr/sbin/lobbyfence', [ 'devices' ]), null),
		L.resolveDefault(network.getHostHints(), null)
	]).then(function(r) {
		var byMac = {}, order = [], notLan = {};
		function get(mac) {
			mac = String(mac || '').toLowerCase();
			if (!isMac(mac)) return null;
			if (!byMac[mac]) { byMac[mac] = { mac: mac, name: '', ipv4: [], ipv6: [] }; order.push(mac); }
			return byMac[mac];
		}
		function add(arr, a) { if (a && arr.indexOf(a) < 0) arr.push(a); }
		try {
			JSON.parse((r[0] && r[0].code === 0 && r[0].stdout) || '[]').forEach(function(d) {
				var e = get(d.mac);
				L.toArray(d.notlan).forEach(function(m) { notLan[String(m).toLowerCase()] = true; });
				if (!e) return;
				e.name = e.name || d.name || '';
				(d.ipv4 || []).forEach(function(a) { add(e.ipv4, a); });
				(d.ipv6 || []).forEach(function(a) { add(e.ipv6, a); });
			});
		} catch (e) {}
		var hints = r[1];
		if (hints && hints.getMACHints) {
			/* (asked with the address as LuCI has it - capitals: its tables go by that;
			   LuCI also knows the router's own network cards and its neighbours on the
			   internet side - the ISP's gateway: no devices to filter) */
			hints.getMACHints(false).forEach(function(h) {
				var e = notLan[String(h[0] || '').toLowerCase()] ? null : get(h[0]);
				if (!e) return;
				e.name = e.name || hints.getHostnameByMACAddr(h[0]) || '';
				add(e.ipv4, hints.getIPAddrByMACAddr(h[0]));
				if (hints.getIP6AddrByMACAddr) add(e.ipv6, hints.getIP6AddrByMACAddr(h[0]));
			});
		}
		return order.map(function(m) { return byMac[m]; }).filter(function(d) {
			return d.name || d.ipv4.length || d.ipv6.length;
		}).sort(function(a, b) {
			return (b.name ? 1 : 0) - (a.name ? 1 : 0) || (a.name || '').localeCompare(b.name || '') ||
				(v4num(a.ipv4[0]) || 0) - (v4num(b.ipv4[0]) || 0);
		});
	});
}

function deviceLabel(d) {
	var ips = d.ipv4.concat(d.ipv6.length ? [ d.ipv6[0] + (d.ipv6.length > 1 ? ' +' + (d.ipv6.length - 1) : '') ] : []);
	return (d.name || _('Unnamed device')) + (ips.length ? ' - ' + ips.join(', ') : '') + ' - ' + d.mac.toUpperCase();
}

/* pull IPv4 / IPv6 addresses and subnets out of free text (comments allowed) */
function parseAddressList(text) {
	var seen = {}, list = [], ignored = 0;
	String(text || '').split(/\r?\n/).forEach(function(line) {
		line = line.replace(/#.*$/, '').trim();
		if (!line) return;
		line.split(/[\s,;]+/).forEach(function(tok) {
			if (!tok) return;
			if (validAddress(tok)) {
				if (!seen[tok]) { seen[tok] = 1; list.push(tok); }
			}
			else ignored++;
		});
	});
	return { list: list, ignored: ignored };
}

function store(key, value) {
	try {
		if (value === undefined)
			return JSON.parse(window.localStorage.getItem('lobbyfence.' + key));
		window.localStorage.setItem('lobbyfence.' + key, JSON.stringify(value));
	}
	catch (e) {}
	return null;
}

/* The installed test number belongs to the label only. Update offers use
 * the numeric release version, also on routers without a test number. */
function testBuild(status) {
	return status && /^[1-9]\d*$/.test(status.test_build) ? 'Test ' + status.test_build : '';
}

/* is version a newer than b? ("1.10.0" is newer than "1.9.2") */
/* Release notes as they are on GitHub (Markdown) -> their "What's new" part: the
   rest (what LobbyFence is, downloads, how to install) is not news to who updates */
function notesSection(md) {
	var l = String(md || '').replace(/\r/g, '').split('\n'), a = -1, i, fence = false;
	for (i = 0; i < l.length; i++) {
		if (/^\s*```/.test(l[i])) fence = !fence;
		if (fence || !/^#{1,2}\s/.test(l[i])) continue;
		if (a >= 0) return l.slice(a, i).join('\n').trim();
		if (/what.?s new/i.test(l[i])) a = i + 1;
	}
	return (a >= 0 ? l.slice(a) : l).join('\n').trim();
}

/* the little Markdown release notes use, as page elements: headings, lists, paragraphs,
   code, bold, italics and links. Text only ever becomes text, never HTML; pictures,
   tables and HTML tags are left out */
function notesNodes(md) {
	var out = [], list = null, item = null, para = null, code = null;
	function inline(node, text) {
		var re = /`([^`]+)`|!\[[^\]]*\]\([^)]*\)|\[([^\]]+)\]\((https:\/\/[^\s)]+)\)|\*\*(.+?)\*\*(?!\*)|\*([^*\s](?:[^*]*[^*\s])?)\*|<\/?[a-zA-Z][^>]*>/g, at = 0, m, e;
		while ((m = re.exec(text))) {
			if (m.index > at) node.appendChild(document.createTextNode(text.slice(at, m.index)));
			at = re.lastIndex;
			if (m[1]) { e = E('code'); e.textContent = m[1]; }
			else if (m[2]) { e = E('a', { 'href': m[3], 'target': '_blank', 'rel': 'noopener noreferrer' }); e.textContent = m[2].replace(/[*`]/g, ''); }
			else if (m[4]) e = inline(E('strong'), m[4]);
			else if (m[5]) e = inline(E('em'), m[5]);
			else continue;
			node.appendChild(e);
		}
		if (at < text.length) node.appendChild(document.createTextNode(text.slice(at)));
		return node;
	}
	function flush() {
		if (para) { if (para.text.trim()) inline(para.node, para.text.trim()); if (para.node.firstChild && para.top) out.push(para.node); }
		para = item = null;
	}
	String(md || '').replace(/\r/g, '').split('\n').forEach(function(l) {
		var m;
		if (/^\s*```/.test(l)) {
			if (code) { out.push(code); code = null; }
			else { flush(); list = null; code = E('pre'); }
		}
		else if (code)
			code.appendChild(document.createTextNode(l + '\n'));
		else if (!l.trim()) { flush(); }
		else if (/^\s*(\||([-*_]\s*){3,}$)/.test(l)) { flush(); list = null; }
		else if ((m = l.match(/^#{1,6}\s+(.*)$/))) {
			flush(); list = null;
			out.push(inline(E('h5'), m[1]));
		}
		else if ((m = l.match(/^\s*(?:[-*+]|\d+[.)])\s+(.*)$/))) {
			flush();
			if (!list) out.push(list = E('ul'));
			item = E('li');
			list.appendChild(item);
			para = { node: item, text: m[1] };
		}
		else {
			if (!para) {
				/* (indented after a list's item: more of that list) */
				if (list && /^\s{2,}/.test(l)) { item = E('li', { 'class': 'lf-notes-more' }); list.appendChild(item); para = { node: item, text: '' }; }
				else { list = null; para = { node: E('p'), text: '', top: true }; }
			}
			para.text += (para.text ? ' ' : '') + l.trim();
		}
	});
	flush();
	if (code) out.push(code);
	return out;
}

function newerVersion(a, b) {
	var x = String(a).split('.'), y = String(b).split('.');
	for (var i = 0; i < Math.max(x.length, y.length); i++) {
		var d = (parseInt(x[i], 10) || 0) - (parseInt(y[i], 10) || 0);
		if (d)
			return d > 0;
	}
	return false;
}

var RELEASES_URL = 'https://github.com/Femto-Gurifisu/Lobbyfence/releases/latest';

/* Servers file -> Send to LobbyFence: the game servers this router found go to the
 * maintainer through a private form (nobody else sees what is sent; it is deleted
 * once added), and from there into the list LobbyFence comes with. Only
 * servers in these data-centre networks are sent - never a player's own address,
 * which peer-to-peer games show too - and only for the games below. A copy of
 * files/usr/share/lobbyfence/server-networks.txt (tests/safety_static.py checks that they match). */
var SERVER_NETWORKS = '45.32.0.0/16 45.63.0.0/17 45.76.0.0/15 64.176.0.0/15 64.237.32.0/19 65.20.96.0/19 66.42.32.0/19 66.42.64.0/18 66.135.0.0/19 78.141.192.0/18 80.240.16.0/20 95.179.128.0/17 104.156.224.0/19 104.207.128.0/19 104.238.128.0/18 107.191.32.0/19 108.61.0.0/16 136.244.64.0/18 137.220.32.0/19 139.84.128.0/17 139.180.128.0/18 140.82.0.0/18 144.202.0.0/17 149.28.8.0/21 149.28.16.0/20 149.28.32.0/19 149.28.64.0/18 149.28.128.0/17 149.248.0.0/18 155.138.128.0/17 158.247.192.0/18 167.179.64.0/18 173.199.64.0/18 192.248.144.0/20 198.13.32.0/19 199.247.0.0/19 202.182.96.0/19 207.148.0.0/19 207.148.64.0/18 207.246.64.0/18 208.167.224.0/19 208.85.16.0/21 209.222.0.0/19 216.128.128.0/19 216.238.64.0/18 217.69.0.0/20 96.30.192.0/20 43.224.32.0/22 66.245.200.0/21 66.245.208.0/23 66.245.212.0/22 70.34.240.0/20 103.43.72.0/22 108.160.128.0/20 139.180.192.0/19 141.164.32.0/19 185.92.220.0/22 192.248.160.0/19 208.76.220.0/22 209.250.224.0/19 216.128.168.0/21 34.0.0.0/15 34.18.0.0/16 34.48.0.0/16 34.51.0.0/16 34.64.0.0/10 34.128.0.0/10 35.184.0.0/13 35.192.0.0/11 35.224.0.0/12 35.240.0.0/13 136.70.128.0/17 8.234.24.0/21 8.234.128.0/17 8.235.0.0/17 34.6.0.0/15 34.9.0.0/16 34.11.0.0/17 34.12.0.0/16 34.13.128.0/17 34.14.0.0/17 34.14.128.0/18 34.20.128.0/17 34.21.0.0/17 34.21.128.0/17 34.26.0.0/16 34.32.128.0/17 34.34.0.0/17 34.38.0.0/16 34.39.128.0/17 34.53.128.0/17 34.55.0.0/16 34.56.0.0/14 34.62.0.0/16 104.154.32.0/19 104.196.0.0/18 104.196.96.0/19 104.196.128.0/18 104.199.128.0/18 130.211.64.0/19 136.64.0.0/15 136.66.0.0/15 136.70.64.0/18 136.71.0.0/16 136.90.0.0/16 136.107.0.0/16 136.108.0.0/16 136.111.0.0/16 136.112.0.0/14 136.116.0.0/16 192.158.28.0/22 207.175.0.0/16 8.236.192.0/18 136.23.64.0/18 136.83.0.0/18 34.28.0.0/14 136.87.0.0/16 8.228.192.0/19 8.234.32.0/19 34.3.96.0/20 34.4.28.0/22 34.4.32.0/20 34.4.104.0/21 34.4.208.0/20 35.252.32.0/19 136.79.128.0/17 136.85.0.0/17 136.110.0.0/18 8.230.96.0/19 34.46.0.0/16 136.118.0.0/16 8.229.0.0/16 136.119.0.0/16 34.63.0.0/16 8.228.64.0/18 35.252.64.0/18 34.40.128.0/17 34.11.128.0/17 34.41.0.0/16 8.208.0.0/12 3.0.0.0/8 13.32.0.0/11 13.112.0.0/14 13.124.0.0/14 13.184.0.0/14 13.200.0.0/13 13.208.0.0/12 13.224.0.0/12 13.244.0.0/14 13.248.0.0/18 13.248.64.0/21 13.248.72.0/23 13.248.75.0/24 13.248.76.0/22 13.248.80.0/23 13.248.82.0/24 13.248.96.0/19 13.248.128.0/17 13.249.0.0/16 13.250.0.0/15 15.128.0.0/16 15.129.0.0/18 15.129.64.0/20 15.129.80.0/22 15.129.84.0/23 15.129.86.0/24 15.129.96.0/22 15.134.0.0/15 15.143.0.0/16 15.145.0.0/22 15.145.4.0/23 15.145.8.0/21 15.145.16.0/21 15.145.24.0/23 15.148.0.0/16 15.152.0.0/16 15.156.0.0/14 15.160.0.0/15 15.164.0.0/15 15.168.0.0/16 15.175.0.0/16 15.177.0.0/18 15.177.64.0/19 15.177.96.0/22 15.177.100.0/24 15.177.102.0/23 15.177.104.0/22 15.177.108.0/24 15.178.0.0/16 15.181.0.0/17 15.181.128.0/18 15.181.192.0/19 15.181.224.0/20 15.181.240.0/21 15.181.248.0/22 15.181.252.0/23 15.181.254.0/24 15.184.0.0/15 15.188.0.0/16 15.190.0.0/21 15.190.8.0/22 15.190.16.0/20 15.190.32.0/19 15.190.80.0/20 15.190.96.0/19 15.190.128.0/18 15.190.224.0/22 15.190.232.0/21 15.190.240.0/20 15.220.0.0/14 15.228.0.0/15 15.236.0.0/15 16.24.0.0/16 16.162.0.0/15 16.170.0.0/15 18.88.0.0/16 18.128.0.0/9 32.190.0.0/16 34.240.0.0/13 35.42.0.0/16 35.72.0.0/13 35.80.0.0/12 35.152.0.0/13 35.160.0.0/13 43.192.0.0/16 43.193.0.0/18 43.193.64.0/22 43.193.80.0/20 43.194.0.0/20 43.194.16.0/24 43.195.0.0/20 43.195.16.0/22 43.195.20.0/23 43.195.32.0/20 43.195.128.0/17 43.196.0.0/16 43.198.0.0/15 43.200.0.0/13 43.208.0.0/13 43.216.0.0/15 43.218.0.0/16 43.220.0.0/15 43.226.27.0/24 43.249.44.0/22 43.250.192.0/23 44.192.0.0/10 51.20.0.0/16 51.84.0.0/16 52.0.0.0/10 52.88.0.0/13 52.192.0.0/11 54.5.0.0/16 54.6.0.0/15 54.8.0.0/16 54.20.0.0/15 54.25.0.0/21 54.25.14.0/23 54.25.20.0/24 54.25.32.0/19 54.25.82.0/24 54.25.192.0/18 54.26.166.0/24 54.32.0.0/15 54.46.0.0/17 54.54.0.0/15 54.64.0.0/11 54.102.0.0/16 54.112.0.0/18 54.115.0.0/16 54.116.0.0/15 54.136.0.0/15 54.144.0.0/12 54.160.0.0/11 54.192.0.0/12 54.208.0.0/13 54.216.0.0/14 54.220.0.0/15 54.222.0.0/19 54.222.32.0/21 54.222.48.0/21 54.222.57.0/24 54.222.58.0/28 54.222.58.32/27 54.222.64.0/21 54.222.76.0/22 54.222.80.0/20 54.222.96.0/21 54.222.112.0/20 54.222.128.0/17 54.223.0.0/16 54.224.0.0/13 54.232.0.0/14 54.236.0.0/15 54.238.0.0/16 54.239.0.0/19 54.239.32.0/21 54.239.40.128/31 54.239.40.132/31 54.239.40.134/32 54.239.40.152/29 54.239.48.0/20 54.239.64.0/21 54.239.96.0/24 54.239.98.0/23 54.239.100.0/23 54.239.102.0/24 54.239.103.0/25 54.239.103.128/26 54.239.104.0/21 54.239.112.0/23 54.239.114.0/25 54.239.114.128/26 54.239.115.0/25 54.239.116.0/22 54.239.120.0/21 54.239.128.0/18 54.239.192.0/19 54.240.128.0/18 54.240.192.0/21 54.240.200.0/24 54.240.202.0/23 54.240.204.0/22 54.240.208.0/20 54.240.225.0/24 54.240.226.0/23 54.240.228.0/22 54.240.232.0/22 54.240.236.1/32 54.240.236.2/32 54.240.236.5/32 54.240.236.6/32 54.240.236.9/32 54.240.236.10/32 54.240.236.13/32 54.240.236.14/32 54.240.236.17/32 54.240.236.18/32 54.240.236.21/32 54.240.236.22/32 54.240.236.25/32 54.240.236.26/32 54.240.236.29/32 54.240.236.30/32 54.240.236.33/32 54.240.236.34/32 54.240.236.37/32 54.240.236.38/32 54.240.236.41/32 54.240.236.42/32 54.240.236.45/32 54.240.236.46/32 54.240.236.49/32 54.240.236.50/32 54.240.236.53/32 54.240.236.54/32 54.240.236.57/32 54.240.236.58/32 54.240.236.61/32 54.240.236.62/32 54.240.236.65/32 54.240.236.66/32 54.240.236.69/32 54.240.236.70/32 54.240.236.73/32 54.240.236.74/32 54.240.236.77/32 54.240.236.78/32 54.240.236.81/32 54.240.236.82/32 54.240.236.85/32 54.240.236.86/32 54.240.236.89/32 54.240.236.90/32 54.240.236.93/32 54.240.236.94/32 54.240.241.0/24 54.240.242.0/23 54.240.244.0/22 54.240.248.0/21 54.241.0.0/16 54.242.0.0/15 54.244.0.0/14 54.248.0.0/13 63.176.0.0/14 63.180.0.0/14 63.183.0.0/16 78.12.0.0/15 78.14.0.0/15 95.40.0.0/15 107.20.0.0/14 184.32.0.0/14 184.192.0.0/13 216.244.0.0/18 4.144.0.0/12 4.160.0.0/12 4.192.0.0/10 9.169.0.0/16 9.223.0.0/16 13.64.0.0/11 20.0.0.0/11 20.33.0.0/16 20.40.0.0/13 20.48.0.0/12 20.64.0.0/10 20.157.0.0/16 20.160.0.0/12 20.184.0.0/13 20.192.0.0/10 23.96.0.0/13 40.64.0.0/13 40.74.0.0/15 40.76.0.0/14 40.80.0.0/12 40.112.0.0/13 40.120.0.0/14 48.216.0.0/14 51.8.0.0/16 51.10.0.0/15 51.12.0.0/15 51.103.0.0/16 51.104.0.0/15 51.107.0.0/16 51.132.0.0/16 51.140.0.0/14 51.144.0.0/15 52.136.0.0/13 52.148.0.0/14 52.152.0.0/13 52.160.0.0/11 52.224.0.0/11 57.150.0.0/15 57.160.0.0/12 64.236.0.0/16 65.52.0.0/14 68.220.0.0/15 72.144.0.0/14 74.144.0.0/12 74.176.0.0/14 74.240.0.0/14 74.248.0.0/15 102.37.0.0/17 102.133.128.0/17 104.40.0.0/13 104.208.0.0/13 128.24.0.0/16 130.33.0.0/16 130.131.0.0/16 130.213.0.0/16 135.116.0.0/16 135.119.0.0/16 135.224.0.0/15 135.232.0.0/14 135.236.0.0/15 137.116.0.0/16 158.158.0.0/16 168.62.0.0/15 172.128.0.0/10 172.192.0.0/12 172.208.0.0/13 191.232.0.0/13 155.133.224.0/19 162.254.192.0/21 146.66.152.0/21 185.25.180.0/22 103.10.124.0/23 103.28.54.0/23 205.196.6.0/24 45.121.184.0/22 128.116.0.0/17 87.236.32.0/24 95.175.141.0/24 189.1.164.0/24 95.141.40.0/24 185.34.107.0/24 212.102.63.0/24 89.222.108.0/24 89.222.117.0/24 152.233.52.0/24 216.198.196.0/24 216.198.246.0/24';
/* not sent: Minecraft (players' and communities' own servers). Peer-to-peer games
   (the fighting games, Rockstar Games) are: in a match the other players' consoles
   are home addresses - outside the data-centre networks above, so never sent -
   and what is left are the game's own servers: its login and matchmaking servers. */
var NOT_SHARED_GAMES = [ 'minecraft' ];
var SHARE_URL = 'https://docs.google.com/forms/d/e/1FAIpQLSfS_Y-UVb1mTGAK3Gpme3-W1SPbgNqtq7cOawbBT69QMiEoUw/viewform';
var SHARE_MAX = 40000;          /* characters - what one answer in the form holds comfortably */
/* "Share these ports" in the Ports window: LobbyFence's form for games' ports. Only the
   maintainer sees the answers; no account, no e-mail address. Opened filled in: the tick
   ("Did you test these ports well?") has the form's own words. */
var PORTS_URL = 'https://docs.google.com/forms/d/e/1FAIpQLSda32M51XzzlClrSUs_zaFO7-G3BIT2A8W7tEMPA5_sS1MRYQ/viewform';
var PORTS_TESTED = 'entry.2094726422', PORTS_TESTED_YES = 'Yes, in at least 10 full matches: the filter worked and only game servers showed up - no other players, no relays';
var PORTS_TEXT = 'entry.1433345048';
var PORTS_ENOUGH = 60;          /* minutes of play the router should have watched on them */
/* "share": three dots joined by two lines */
var SHARE_ICON = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round">' +
	'<circle cx="18" cy="5" r="2.7"/><circle cx="6" cy="12" r="2.7"/><circle cx="18" cy="19" r="2.7"/><path d="M8.4 10.6l7.2-4.2M8.4 13.4l7.2 4.2"/></svg>';
function shareIcon() {
	var el = E('span', { 'class': 'lf-shareicon', 'aria-hidden': 'true' });
	el.innerHTML = SHARE_ICON;
	return el;
}
/* Relays only pass a game's traffic on: the real server, or the other player, can be
   anywhere. The ones that can be told for certain: Steam's (Valve's part of SERVER_NETWORKS)
   and the ports that connect players to each other or through a relay: STUN / TURN (3478 and
   the ones next to it, Google's 19302) and Steam's own for that (3478, 4379, 4380 - Steam
   Support, "Required Ports for Steam"). Not 5349, TURN's other port: League of Legends'
   servers use 5000-5500. */
var RELAY_NETWORKS = '155.133.224.0/19 162.254.192.0/21 146.66.152.0/21 185.25.180.0/22 103.10.124.0/23 103.28.54.0/23 205.196.6.0/24 45.121.184.0/22';
var RELAY_PORTS = [ [ 3478, 3481 ], [ 4379, 4380 ], [ 19302, 19309 ] ];

function ip4num(s) {
	var m = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(String(s)), n = 0;
	if (!m) return -1;
	for (var i = 1; i <= 4; i++) {
		if (+m[i] > 255) return -1;
		n = n * 256 + (+m[i]);
	}
	return n;
}

var netLists = {};
function inNetworks(ip, text) {
	var a = ip4num(ip);
	if (a < 0) return false;
	if (!netLists[text])
		netLists[text] = text.split(/\s+/).map(function(c) {
			var p = c.split('/'), size = Math.pow(2, 32 - (+p[1])), base = ip4num(p[0]);
			return [ base - base % size, size ];
		});
	return netLists[text].some(function(n) { return a >= n[0] && a < n[0] + n[1]; });
}
function inServerNetwork(ip) { return inNetworks(ip, SERVER_NETWORKS); }
/* a game played peer-to-peer: what its zone finds are the other players */
function peerGame(p) { return !!p && (p.group === 'fighting' || p.id === 'gta'); }
/* What the map has of a zone's last day of play (the 24 hours up to the newest sighting):
   how many addresses, in how many places, how many of them in data centres LobbyFence knows
   and how many are Steam's relays; the others (outside those data centres) and their places.
   Players' homes are each in a town of its own, a game's servers share a few places. */
function seenOnMap(servers) {
	var newest = servers.reduce(function(t, s) { return Math.max(t, s.ts); }, 0), all = {}, away = {};
	var out = { n: 0, places: 0, known: 0, relays: 0, other: 0, otherPlaces: 0 };
	servers.forEach(function(s) {
		if (s.lat == null || s.ts < newest - 86400) return;
		var at = s.lat.toFixed(1) + ',' + s.lon.toFixed(1);
		out.n++;
		all[at] = 1;
		if (inNetworks(s.ip, RELAY_NETWORKS)) out.relays++;
		if (inServerNetwork(s.ip)) out.known++;
		else { out.other++; away[at] = 1; }
	});
	out.places = Object.keys(all).length;
	out.otherPlaces = Object.keys(away).length;
	return out;
}

/* a game whose servers can be shared: a listed game (not "Any game", Custom or
   Minecraft) - for a peer-to-peer one that means its own servers, the players are
   outside SERVER_NETWORKS */
function shareableGame(id) {
	if (NOT_SHARED_GAMES.indexOf(id) >= 0) return null;
	for (var i = 0; i < PRESETS.length; i++)
		if (PRESETS[i].id === id)
			return (PRESETS[i].group === 'pc' || PRESETS[i].group === 'mobile' || PRESETS[i].group === 'fighting') ? PRESETS[i] : null;
	return null;
}

/* does a zone watch every server port (1024-65535) - for its devices as a whole, or
   for a device type of its own (remote_port_<type> / port_<type>)? Then other
   programs' servers show up among its finds too (voice chat, launchers), so they
   are never sent as the game's - the router exports them as <game>_allports
   (zone_all_ports there). No server ports at all: the same. (One that blocks relays
   looks at every high port as well, but the router keeps what it only saw there
   apart, in a list of that name too.) */
function coversAllPorts(ranges) {
	var at = 1024, moved = true;
	while (moved && at <= 65535) {
		moved = false;
		ranges.forEach(function(r) { if (r[0] <= at && r[1] >= at) { at = r[1] + 1; moved = true; } });
	}
	return at > 65535;
}
function highPorts(z) { return z.block_relays === '1'; }
function zoneAllPorts(z) {
	var main = portRanges(z.remote_port).concat(portRanges(z.port)), types = {};
	if (!main.length || coversAllPorts(main))
		return true;
	Object.keys(z).forEach(function(k) {
		var m = /^(remote_port|port)_([a-z0-9]+)$/.exec(k);
		if (m) types[m[2]] = (types[m[2]] || []).concat(portRanges(z[k]));
	});
	return Object.keys(types).some(function(t) { return types[t].length && coversAllPorts(types[t]); });
}

/* the part of an export that may be shared: the games' own names (not the zones'
   labels), and per game each data-centre server this router found once - with its
   location. Imported ones are not sent back (the router's once-a-day send leaves them
   out too); the ones LobbyFence comes with are not in an export at all. */
function shareServers(text) {
	var games = [], byId = {}, cur = null, n = 0, left = 0, known = 0, ver = '';
	String(text || '').split(/\r?\n/).forEach(function(line) {
		var m = /^# exported .* - (LobbyFence [0-9][0-9.]*)\s*$/.exec(line), t;
		if (m) ver = m[1];
		t = line.trim().split(/\s+/);
		if (!t[0] || t[0].charAt(0) === '#' || t[0] === 'lobbyfence-servers')
			return;
		if (t[0] === 'game') {
			var p = shareableGame(t[1]);
			cur = p ? (byId[p.id] || (byId[p.id] = { id: p.id, label: String(p.en || p.label), seen: {}, rows: [] })) : false;   /* (English: it goes to the shared list) */
			if (cur && games.indexOf(cur) < 0) games.push(cur);
			return;
		}
		if (cur === null)
			return;
		if (cur && t.length > 5 && t[5] === 'imported') {
			known++;
			return;
		}
		if (!cur || t.length < 5 || !inServerNetwork(t[0]) || !/^-?\d{1,3}(\.\d+)?$/.test(t[1]) ||
		    !/^-?\d{1,3}(\.\d+)?$/.test(t[2]) || Math.abs(+t[1]) > 90 || Math.abs(+t[2]) > 180 ||
		    !/^([A-Z]{2}|--)$/.test(t[3]) || !/^\d{1,12}$/.test(t[4])) {
			left++;
			return;
		}
		if (cur.seen[t[0]]) return;
		cur.seen[t[0]] = true;
		cur.rows.push(t.slice(0, 5).join(' '));
		n++;
	});
	games = games.filter(function(g) { return g.rows.length; });
	/* too much for one answer: the most recently seen servers (the rest go next time) */
	var size = games.reduce(function(s, g) {
		return g.rows.reduce(function(s, r) { return s + r.length + 1; }, s + g.id.length + g.label.length + 7);
	}, 200), more = 0;
	if (size > SHARE_MAX) {
		var all = [];
		games.forEach(function(g) { g.rows.forEach(function(r) { all.push({ g: g, r: r, t: +r.split(' ')[4] }); }); });
		all.sort(function(a, b) { return b.t - a.t; });
		size = games.reduce(function(s, g) { return s + g.id.length + g.label.length + 7; }, 200);
		games.forEach(function(g) { g.keep = []; });
		all.forEach(function(x) {
			if (size + x.r.length + 1 > SHARE_MAX) { more++; return; }
			size += x.r.length + 1;
			x.g.keep.push(x.r);
		});
		games.forEach(function(g) { g.rows = g.rows.filter(function(r) { return g.keep.indexOf(r) >= 0; }); });
		games = games.filter(function(g) { return g.rows.length; });
		n -= more;
	}
	var out = [ 'lobbyfence-servers 1',
		'# sent with Send to LobbyFence' + (ver ? ' - ' + ver : '') + ' - game servers in data-centre networks only' ];
	games.forEach(function(g) { out.push('game ' + g.id + ' ' + g.label); out = out.concat(g.rows); });
	return { text: out.join('\n') + '\n', n: n, left: left, known: known, more: more,
		games: games.map(function(g) { return { id: g.id, label: g.label, n: g.rows.length }; }) };
}

/* ------------------------------------------------------------- view */

/* OpenWrt: LobbyFence as a home-screen app, like on the other firmwares (its
 * name and icons, the tip on phones, opened from the home screen without
 * LuCI's menus) - lf-app.js, shared with the other firmwares, does it all */
(function() {
	var res = window.L && L.env && L.env.resource, s;
	if (EMBED || !res || !document.head || document.getElementById('lf-appjs'))
		return;
	s = document.createElement('script');
	s.id = 'lf-appjs';
	s.async = true;
	s.src = String(res).replace(/\/resources\/?$/, '') + '/lobbyfence/lf-app.js';
	document.head.appendChild(s);
})();

/* The page's language (lf-i18n.js, shared with the other firmwares). On
 * OpenWrt the file is fetched here (anew each time - it says which languages
 * there are); elsewhere the router's page has it already. */
function i18nReady() {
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
	}).catch(function(err) {
		noteError('i18n', 'lf-i18n.js: ' + (err && err.message || err));
	});
}

/* The router's own messages about the geolocation service (written in
 * English by /usr/sbin/lobbyfence), in the page's language where known */
function routerText(msg) {
	var s = String(msg == null ? '' : msg), m;
	var fixed = {
		'request failed (network error or rate limited)': _('request failed (network error or rate limited)'),
		'could not make the request: awk stopped (the debug report shows why)': _('could not make the request: awk stopped (the debug report shows why)'),
		'no answer - check the router\'s internet connection and DNS, or the service is rate limiting':
			_('no answer - check the router\'s internet connection and DNS, or the service is rate limiting'),
		'unexpected answer from the service': _('unexpected answer from the service')
	};
	if (Object.prototype.hasOwnProperty.call(fixed, s))
		return fixed[s];
	if ((m = /^unexpected response from (.+)$/.exec(s)))
		return _('unexpected response from %s').format(m[1]);
	if ((m = /^the service answered but could not locate (.+)$/.exec(s)))
		return _('the service answered but could not locate %s').format(m[1]);
	if ((m = /^rate limit reached \((\d+) lookups per minute, or the service asked to wait\) - try again in a minute$/.exec(s)))
		return nfmt(_('rate limit reached (%d lookups per minute, or the service asked to wait) - try again in a minute'), +m[1]);
	return s;
}

/* the router's answers to remove-servers (one per run) in the page's language:
 * "removed 5 chosen server(s) of cod - 2 of them were learned by zones set to
 * it; ..." - an answer of another kind as the router wrote it */
function removedText(all) {
	var n = 0, learned = 0, chosen = false, other = null, t;
	(all || []).forEach(function(r) {
		var s = String(r && r.stdout || '').trim(), m;
		if ((m = /^removed (\d+) (chosen )?server\(s\) of .*?(?: - (\d+) (?:of them )?were learned by zones set to it;.*)?$/.exec(s))) {
			n += +m[1];
			chosen = chosen || !!m[2];
			learned += +(m[3] || 0);
		}
		else if (s)
			other = s;
	});
	if (other != null)
		return other;
	t = nfmt(chosen ? _('Removed %d chosen server(s).') : _('Removed %d server(s).'), n);
	if (learned && chosen)
		t += ' ' + nfmt(_('%d of them were learned by zones set to this game - if they show up again, they are learned again.'), learned);
	else if (learned)
		t += ' ' + nfmt(_('%d were learned by zones set to this game - they are learned again while you play.'), learned);
	return t;
}

/* a sentence with a live part in it (a number that counts down, a link), where
 * its %s is - the part's place differs between languages */
function fillIn(text, node) {
	var i = String(text).indexOf('%s');
	return i < 0 ? [ text, ' ', node ] : [ text.slice(0, i), node, text.slice(i + 2) ];
}

/* LuCI draws its menu and this page's tabs (Map, Zones) itself, with LuCI's
 * own translations - not LobbyFence's: where LobbyFence has the page's language
 * those two say what its pages say (Korean LuCI calls the tab 영역, its word for
 * firewall zones; LobbyFence's pages say 존); else LuCI's stay */
function luciTabs() {
	if (window.LF_PLATFORM || !document.querySelectorAll)
		return;
	var names = { map: _('Map'), zones: _('Zones') }, en = { map: 'Map', zones: 'Zones' };
	Array.prototype.forEach.call(document.querySelectorAll('a[href*="/admin/services/lobbyfence/"]'), function(a) {
		var m = /\/admin\/services\/lobbyfence\/(map|zones)\/?$/.exec(a.getAttribute('href') || ''), text = (a.textContent || '').trim();
		if (m && text !== names[m[1]] && (names[m[1]] !== en[m[1]] || text === en[m[1]]))
			a.textContent = names[m[1]];
	});
}

/* LuCI keeps its menu as long as someone is signed in: one from before LobbyFence was
 * installed has no "Services > LobbyFence", and the page no Map / Zones tabs. Then it is
 * fetched anew and the page loaded again - once */
function freshMenu() {
	var m = ui.menu, path = L.env && L.env.dispatchpath || [];
	if (window.LF_PLATFORM || !m || typeof m.load !== 'function' || typeof m.flushCache !== 'function' || path[2] !== 'lobbyfence')
		return Promise.resolve();
	return Promise.resolve(m.load()).then(function(n) {
		path.slice(0, 3).forEach(function(k) { n = n && n.children && n.children[k]; });
		if (n)
			window.sessionStorage.removeItem('lobbyfence.menu');
		else if (!window.sessionStorage.getItem('lobbyfence.menu')) {
			window.sessionStorage.setItem('lobbyfence.menu', '1');
			m.flushCache();
			window.location.reload();
			return new Promise(function() {});   /* (the page is on its way out) */
		}
	}).catch(function() {});
}

/* the tables with names and notes in them, in the page's language */
function staticTables() {
	themeTable();
	presetTable();
}

return view.extend({
	load: function() {
		var self = this;
		return Promise.all([
			uci.load('lobbyfence'),
			L.resolveDefault(uci.changes(), {}),
			i18nReady().then(staticTables),
			freshMenu()
		]).then(function(r) {
			/* changes saved earlier (e.g. before switching tabs) but not applied yet */
			self.pendingApply = !!(r[1] && r[1].lobbyfence && r[1].lobbyfence.length);
		});
	},

	render: function() {
		var self = this;

		injectCss();
		luciTabs();
		window.setTimeout(luciTabs, 1500);

		this.circles = {};
		this.polygons = {};
		this.dirty = {};
		this.markers = [];
		this.servers = [];
		this.countries = [];
		this.rules = { allow: [], block: [] };
		this.zone = null;
		this.drawMode = null;
		this.draft = [];
		this.tab = 'in';
		this.filter = '';
		this.status = null;
		this.running = false;
		this.statusKnown = false;   /* (the router's first answer is in) */
		this.apiResult = null;
		this.full = false;
		this.globe = !!store('globe');
		this.distanceUnit = store('distanceUnit') === 'mi' ? 'mi' : 'km';
		var vo = store('viewopts') || {};
		this.endless = vo.endless === true;           /* the world repeats left and right (off by default) */
		this.fill = vo.size === 'fill';               /* zoomed out: the world from side to side (default: all of it) */
		this.borders = vo.borders !== false;          /* country borders drawn */
		this.labels = vo.labels !== false;            /* place names on the map (off: a plain map) */
		this.states = vo.states === true;             /* state borders and their short names */
		this.constrainFn = function(lngLat, zoom) { return self.constrainView(lngLat, zoom); };
		this.passFn = function(lngLat, zoom) { return { center: lngLat, zoom: zoom }; };
		this.borderless = !!vo.borderless;            /* map fills the browser window, no frame */
		this.panelHidden = !!store('nopanel');
		/* (Tactical, replaced by Cyberpunk in 1.5.0: whoever had it gets the new one) */
		var savedTheme = store('theme') === 'tactical' ? 'cyberpunk' : store('theme');
		this.themeName = THEMES[savedTheme] ? savedTheme : DEFAULT_THEME;

		uci.sections('lobbyfence', 'zone').forEach(function(z) {
			self.circles[z['.name']] = parseCircles(z.circle);
			self.polygons[z['.name']] = parsePolygons(z.polygon);
		});

		/* toolbar */
		this.zoneSelect = pageList(E('select', {
			'class': 'lf-select lf-b-zone',
			'title': _('Zone'),
			'change': function() { self.showZone(this.value); }
		}));
		this.addButton = E('button', {
			'class': 'lf-btn lf-b-draw',
			'click': function(ev) { ev.preventDefault(); self.setDrawMode(self.drawMode === 'circle' ? null : 'circle'); }
		}, _('Add circle'));
		this.polyButton = E('button', {
			'class': 'lf-btn lf-b-draw',
			'click': function(ev) {
				ev.preventDefault();
				if (self.drawMode !== 'polygon')
					self.setDrawMode('polygon');
				else if (self.draft.length >= 3)
					self.finishPolygon();
				else
					self.setDrawMode(null);
			}
		}, _('Draw polygon'));
		this.undoButton = E('button', {
			'class': 'lf-btn lf-undocorner lf-b-row', 'style': 'display:none', 'title': _('Take back the last corner (Backspace)'),
			'click': function(ev) { ev.preventDefault(); self.undoDraftPoint(); }
		}, _('Undo corner'));
		this.deleteButton = E('button', {
			'class': 'lf-btn',
			'title': _('Delete the zone shown on the map'),
			'click': function(ev) { ev.preventDefault(); self.confirmDeleteZone(); }
		}, _('Delete zone'));
		this.fitButton = E('button', {
			'class': 'lf-btn lf-b-map',
			'title': _('Show the whole world - and keep it that way'),
			'click': function(ev) { ev.preventDefault(); self.viewBack = true; self.fitWorldView(true); }
		}, _('Fit'));
		this.globeButton = E('button', {
			'class': 'lf-btn lf-b-map',
			'click': function(ev) { ev.preventDefault(); self.setGlobe(!self.globe); }
		}, _('Globe'));
		this.viewButton = E('button', {
			'class': 'lf-btn', 'title': _('Map view options'), 'aria-haspopup': 'true',
			'click': function(ev) { ev.preventDefault(); ev.stopPropagation(); self.toggleViewMenu(); }
		}, _('View ▾'));
		this.viewMenu = E('div', { 'class': 'lf-menu', 'style': 'display:none', 'click': function(ev) { ev.stopPropagation(); } });
		document.addEventListener('click', function() { self.toggleViewMenu(false); });
		this.panelButton = E('button', {
			'class': 'lf-btn lf-b-panel',
			'title': _('Show or hide the side panel'),
			'click': function(ev) { ev.preventDefault(); self.setPanel(self.panelHidden); }
		}, _('Panel'));
		this.fullButton = E('button', {
			'class': 'lf-btn lf-b-full',
			'title': _('Use the whole screen for the map'),
			'click': function(ev) { ev.preventDefault(); self.toggleFull(); }
		}, _('Full screen'));
		this.themeSelect = pageList(E('select', {
			'class': 'lf-select lf-b-theme',
			'title': _('Colour theme'),
			'change': function() { self.applyTheme(this.value); }
		}, THEME_ORDER.map(function(k) {
			return E('option', { 'value': k }, THEMES[k].label);
		})));

		/* map area */
		this.mapNode = E('div', { 'style': 'position:absolute;inset:0' });
		this.overlay = E('div', { 'class': 'lf-overlay' });
		this.message = E('div', { 'class': 'lf-message' }, E('em', {}, _('Loading map…')));

		/* side panel */
		this.statusSec = E('div', { 'class': 'lf-sec' });
		this.lagSec = E('div', { 'class': 'lf-sec lf-lag' });
		/* remember LobbyFence settings changed while a save is on its way (see saveUci) */
		if (!uci.lfWrapped) {
			uci.lfWrapped = true;
			(uci.state ? [ 'set', 'unset', 'add', 'remove' ] : [ 'set', 'unset' ]).forEach(function(m) {
				var orig = uci[m];
				uci[m] = function() {
					var args = arguments, res = orig.apply(uci, args);
					if (self.inFlight && args[0] === 'lobbyfence')
						self.inFlight.push(function() { orig.apply(uci, args); });
					return res;
				};
			});
			if (uci.state && uci.state.values)
				this.steadyUci();
		}
		[ this.statusSec, this.lagSec ].forEach(function(sec) {
			sec.addEventListener('focusout', function() {
				window.setTimeout(function() {
					if (self.statusDeferred && !self.editingPanel()) {
						self.statusDeferred = false;
						self.renderStatus();
					}
				}, 0);
			});
		});
		this.regionSec = E('div', { 'class': 'lf-sec' });
		this.tabsNode = E('div', { 'class': 'lf-tabs' });
		this.searchInput = E('input', {
			'class': 'lf-input', 'type': 'search', 'placeholder': _('Search IP / country'), 'title': _('Search by IP address or two-letter country code'),
			'input': function() { self.filter = this.value.trim().toLowerCase(); self.renderServers(); }
		});
		this.listNode = E('div', { 'class': 'lf-list' });
		this.range = RANGES.some(function(r) { return r[0] === store('range'); }) ? store('range') : 'active';
		this.rangeSelect = pageList(E('select', {
			'class': 'lf-select', 'title': _('Which learned servers to show'),
			'change': function() { self.range = this.value; store('range', self.range); self.drawServers(); self.renderServers(); }
		}, [
			E('option', { 'value': 'active', 'title': _('Servers your device is exchanging game traffic with right now') }, _('Active now')),
			E('option', { 'value': 'hour' }, _('Last hour')),
			E('option', { 'value': 'day' }, _('Last 24 hours')),
			E('option', { 'value': 'all' }, _('All learned'))
		]));
		this.rangeSelect.value = this.range;
		this.ccFilter = '';
		this.countrySelect = pageList(E('select', {
			'class': 'lf-select', 'title': _('Show servers of one country'),
			'change': function() { self.ccFilter = this.value; self.drawServers(); self.renderServers(); }
		}, E('option', { 'value': '' }, _('All countries'))));
		this.forgetButton = E('button', {
			'class': 'lf-btn lf-sm', 'title': _('Forget every server this zone has learned'),
			'click': function(ev) { ev.preventDefault(); self.confirmForgetAll(); }
		}, _('Clear'));

		this.notice = E('div', { 'class': 'lf-notice' });

		this.app = E('div', { 'class': 'lf-app' }, [
			E('div', { 'class': 'lf-bar' }, [
				this.zoneSelect,
				E('button', {
					'class': 'lf-btn lf-primary',
					'click': function(ev) { ev.preventDefault(); self.openNewZone(); }
				}, _('New zone…')),
				this.deleteButton,
				this.addButton,
				this.polyButton,
				this.undoButton,
				this.fitButton,
				this.globeButton,
				E('span', { 'class': 'lf-menuwrap' }, [ this.viewButton, this.viewMenu ]),
				this.panelButton,
				this.fullButton,
				E('span', { 'class': 'lf-spacer' }),
				this.saveBar = this.makeSaveBar(),
				this.themeSelect
			]),
			this.notice,
			E('div', { 'class': 'lf-body' }, [
				this.mapWrap = E('div', { 'class': 'lf-mapwrap' }, [ this.backNode = E('div', { 'class': 'lf-back' }), this.mapNode, this.fxNode = E('div', { 'class': 'lf-fx' }), this.message, this.overlay ]),
				this.panelNode = E('div', { 'class': 'lf-panel' }, [
					E('div', { 'class': 'lf-pcols' }, [
						E('div', { 'class': 'lf-pinfo' }, [
							this.statusSec,
							this.lagSec,
							this.regionSec
						]),
						E('div', { 'class': 'lf-pservers' }, [
							this.tabsNode,
							E('div', { 'class': 'lf-search' }, [ this.searchInput,
								E('div', { 'class': 'lf-search-opts' }, [ this.countrySelect, this.rangeSelect, this.forgetButton ]) ]),
							this.listNode
						])
					])
				]),
				this.panelTab = E('button', {
					'class': 'lf-btn lf-ptab', 'type': 'button',
					'click': function(ev) { ev.preventDefault(); self.setPanel(self.panelHidden); }
				})
			])
		]);

		this.applyTheme(this.themeName, true);
		this.setPanel(!this.panelHidden, true);
		if (this.borderless)
			this.setBorderless(true, true);
		this.refreshZoneSelect();
		this.showZone(this.zoneSelect.value || null);

		document.addEventListener('keydown', function(ev) { self.onKey(ev); });
		document.addEventListener('keydown', function(ev) { self.onWindowKey(ev); }, true);
		watchPresses();
		window.addEventListener('resize', function() { self.fitWide(); self.fitTall(); });
		this.waitForAttach().then(function() { self.fitWide(); self.watchPanel(); self.watchHeight(); });
		[ 'fullscreenchange', 'webkitfullscreenchange' ].forEach(function(t) {
			document.addEventListener(t, function() {
				var fsEl = document.fullscreenElement || document.webkitFullscreenElement;
				if (fsEl === document.documentElement)
					self.nativeFull = true;
				else if (self.nativeFull) {
					self.nativeFull = false;
					self.setFull(false);
				}
			});
		});

		loadMaplibre().then(function(ml) {
			self.ml = ml;
			return Promise.all([ loadBaseStyle(), self.waitForAttach() ]);
		}).then(function(res) {
			self.baseStyle = res[0];
			self.initMap();
		}).catch(function(err) {
			self.showMapError(err);
		});

		/* every 5 s while the page is looked at: nothing while it's in a background
		   tab or the screen is off (each question costs the router some work), and
		   every 30 s while LobbyFence is switched off (nothing changes then) */
		poll.add(function() {
			if (document.hidden)
				return;
			if (self.status && self.status.enabled === false && Date.now() - (self.lastRefresh || 0) < 30000)
				return;
			return self.refresh();
		}, 5);
		document.addEventListener('visibilitychange', function() {
			if (!document.hidden && Date.now() - (self.lastRefresh || 0) > 5000)
				self.refresh();
		});
		window.setInterval(function() { self.tick(); }, 1000);

		return E('div', { 'class': 'cbi-map' }, [ E('h2', {}, _('LobbyFence')), this.app ]);
	},

	waitForAttach: function() {
		var node = this.mapNode;
		return new Promise(function(resolve) {
			(function check(n) {
				if (document.body.contains(node) || n > 100)
					resolve();
				else
					window.requestAnimationFrame(function() { check(n + 1); });
			})(0);
		});
	},

	theme: function() {
		return THEMES[this.themeName] || THEMES[DEFAULT_THEME];
	},

	styleFor: function() {
		var t = this.theme(), style;
		this.nameLayers = [];
		if (t.satellite || this.baseStyle) {
			style = t.satellite ? satelliteStyle(this.baseStyle) : themedStyle(this.baseStyle, t);
			style = edgeNames(countryPlaces(addStateLayers(addExtraLabels(localizeLabels(drawableNames(style))), t, this.states, this.labels)));
			/* (as the basemap has them: sizeNames starts from these) */
			this.nameLayers = style.layers.filter(function(l) { return readableSize(l, 0, 1) !== null; })
				.map(function(l) { return { id: l.id, type: l.type, layout: Object.assign({}, l.layout) }; });
			this.nameNow = this.nameRule();
			style = readableLabels(style, this.nameNow[0], this.nameNow[1]);
		}
		else style = rasterStyle(t);
		/* Loading a flat style even briefly can clamp a polar view back to
		 * the equator before style.load gets to restore the globe. */
		if (this.globe) style.projection = { type: 'globe' };
		return style;
	},

	/* drawn finer than the screen where that shows (drawRatio): again when the map's size
	   changes, and with it the browser's zoom or the monitor the window is on */
	sharpen: function() {
		var map = this.map, node = this.mapNode, was = this.fineRatio, t = this.theme(), sea = t.back ? t.map.water : '', r;
		if (!map || typeof map.setPixelRatio !== 'function')
			return;
		if (this.slowGl === undefined)
			this.slowGl = softwareGl(map.getCanvas());
		r = drawRatio(node.clientWidth, node.clientHeight, window.devicePixelRatio || 1, this.slowGl);
		if (r === was && sea === this.seaNow)
			return;
		this.fineRatio = r;   /* (first: a new resolution is a new size to MapLibre, and comes back here) */
		this.seaNow = sea;
		crispNames(map, r ? 2 : 1, sea);
		if (r !== was && (r || was))
			map.setPixelRatio(r);
	},

	/* the names' size on a map of this size: [ the least, times the basemap's own ] */
	nameRule: function() {
		var min;
		if (phoneWide())
			return [ 12, 1.08 ];
		min = nameSize(512 * Math.pow(2, this.fitZoom()));
		return [ min, nameGrow(min) ];
	},

	/* ...again when the map's size has changed: full screen, another window, View > Map
	   size. (Once it has settled: every change has the names laid out anew) */
	sizeNames: function() {
		var self = this;
		window.clearTimeout(this.nameTimer);
		this.nameTimer = window.setTimeout(function() {
			var map = self.map, rule = self.nameRule(), v = self.viewSize();
			if (!map || !self.styleReady || !(v.W > 0 && v.H > 0) || String(rule) === String(self.nameNow))
				return;
			self.nameNow = rule;
			self.nameLayers.forEach(function(l) {
				if (map.getLayer(l.id))
					map.setLayoutProperty(l.id, 'text-size', readableSize(l, rule[0], rule[1]));
			});
		}, 250);
	},

	applyTheme: function(name, initial) {
		var self = this, t;
		this.themeName = THEMES[name] ? name : DEFAULT_THEME;
		t = this.theme();
		if (!initial)
			store('theme', this.themeName);
		this.themeSelect.value = this.themeName;
		[ 'warn', 'bad', 'good', 'link' ].forEach(function(k) { self.app.style.removeProperty('--lf-' + k); });
		Object.keys(t.ui).forEach(function(k) { self.app.style.setProperty('--lf-' + k, t.ui[k]); });
		/* past the world's edge (a map area wider or taller than the world) the
		   map shows the style's sea, not an empty strip */
		self.app.style.setProperty('--lf-sea', (t.map && t.map.water) || t.sea || '#0b1622');
		self.app.style.setProperty('--lf-space', spaceColor(t));
		this.app.classList.toggle('lf-dark', !!t.dark);
		if (this.fxNode && this.fxNode.getAttribute('data-fx') !== (t.fx || '')) {
			this.fxNode.setAttribute('data-fx', t.fx || '');
			this.fxNode.innerHTML = '';
			themeFx(t.fx, this).forEach(function(n) { self.fxNode.appendChild(n); });
		}
		if (this.backNode && this.backNode.getAttribute('data-back') !== (t.back || '')) {
			this.backNode.setAttribute('data-back', t.back || '');
			this.backNode.innerHTML = '';
			skyBack(t.back, this).forEach(function(n) { self.backNode.appendChild(n); });
			this.sharpen();   /* (the sea see-through, or no longer) */
		}

		this.renderServers();
		this.renderStatus();
		if (this.map && this.styleReady)
			this.map.setStyle(this.styleFor(), { diff: false });
	},

	showMapError: function(err) {
		noteError('map', 'the map could not be shown: ' + (err && (err.stack || err.message) || err));
		var msg = (this.ml && this.ml.GPUInitializationError && err instanceof this.ml.GPUInitializationError)
			? _('Your browser could not start WebGL2, which the map needs. Try another browser or enable hardware acceleration.')
			: _('The map could not be loaded (%s). This page needs internet access from your browser.').format(err && err.message || err);
		this.message.style.display = 'flex';
		this.message.innerHTML = '';
		this.message.appendChild(E('p', {}, [ msg, E('br'), _('Circles can still be edited in the panel.') ]));
	},

	/* ------------------------------------------------- full screen */

	/* The whole page goes full screen, not only the map's part of it: a browser in
	   full screen shows one element and what is in it, nothing else. The windows
	   (updates, ports, devices ...) and messages are beside the map's part in the
	   page - they stayed out of sight until full screen was left. The map covers
	   everything else (lf-full). */
	toggleFull: function() {
		var page = document.documentElement, req = page.requestFullscreen || page.webkitRequestFullscreen;
		var fsEl = document.fullscreenElement || document.webkitFullscreenElement;
		var exit = document.exitFullscreen || document.webkitExitFullscreen;

		if (this.full) {
			if (fsEl && exit)
				try { exit.call(document); } catch (e) {}
			this.setFull(false);
			return;
		}
		/* the CSS version always works; the real one where the browser allows it */
		this.setFull(true);
		if (req)
			try {
				var p = req.call(page);
				if (p && p.catch) p.catch(function() {});
			} catch (e) {}
	},

	/* a touch screen, and the page around the map scrolls (not full screen) */
	touchScroll: function() {
		var coarse = false;
		try { coarse = !!(window.matchMedia && window.matchMedia('(pointer: coarse)').matches && !window.matchMedia('(pointer: fine)').matches); } catch (e) {}
		return coarse && !this.full && !this.borderless;
	},

	/* one finger always moves the map (it used to scroll the page on phones, with
	   two fingers for the map - clunky); kept for full screen / borderless switches */
	updateTouchGestures: function() {
		var cg = this.map && this.map.cooperativeGestures;
		if (cg && typeof cg.disable === 'function' && cg.isEnabled())
			cg.disable();
	},

	/* Reset / Save / Save & Apply in the toolbar: borderless and full screen
	   cover the page's own buttons at the bottom (shown only then) */
	makeSaveBar: function() {
		var self = this;
		function btn(cls, label, title, run) {
			var b = E('button', { 'class': 'lf-btn ' + cls, 'title': title, 'click': function(ev) {
				ev.preventDefault();
				if (b.disabled) return;
				b.disabled = true;
				Promise.resolve().then(run).catch(function(err) {
					ui.addNotification(null, E('p', {}, [ errText(err) ]), 'error');
				}).then(function() { b.disabled = false; });
			} }, label);
			return b;
		}
		return E('span', { 'class': 'lf-savebar' }, [
			btn('lf-savebtn-reset', _('Reset'), _('Throw away the changes that were not applied'), function() { return self.handleReset(); }),
			btn('lf-savebtn-save', _('Save'), _('Keep the changes without applying them yet'), function() { return self.handleSave(); }),
			btn('lf-primary lf-savebtn-apply', _('Save & Apply'), _('Save the changes and put them into effect'), function() {
				return typeof self.handleSaveApply === 'function' ? self.handleSaveApply(null, '0') : self.handleSave();
			})
		]);
	},

	/* the map covers the whole window: the page's dialogs and messages must come
	   above it (LuCI's Bootstrap and Material themes put them below: z-index 900) */
	updateFullPage: function() {
		var whole = !!(this.full || this.borderless);
		document.body.classList.toggle('lf-fullpage', whole);
		document.body.style.overflow = whole ? 'hidden' : '';   /* (no scroll bar for the page behind) */
	},

	setFull: function(on) {
		var self = this;
		this.full = !!on;
		this.updateTouchGestures();
		this.app.classList.toggle('lf-full', this.full || this.borderless);
		this.updateFullPage();
		this.fullButton.classList.toggle('lf-on', this.full);
		this.fullButton.textContent = this.full ? _('Exit full screen') : _('Full screen');
		window.setTimeout(function() { self.fitWide(); self.fitTall(); if (self.map) self.map.resize(); }, 60);
	},

	/* The panel over the map (a wide screen): the map's camera leaves the part
	   under it out - Fit, zooming out and zooming to a shape use what is still
	   in view - and its credits move out from under it. Again whenever the
	   panel or the map changes size, or the panel is folded away or back. */
	watchPanel: function() {
		var self = this, queued = false;
		function later() {
			if (queued) return;
			queued = true;
			/* (in the next frame: a change made while the browser reports sizes
			   would only be reported again) */
			window.requestAnimationFrame(function() { queued = false; self.fitPanel(); });
		}
		if (typeof window.ResizeObserver === 'function') {
			this.panelWatch = new window.ResizeObserver(later);
			this.panelWatch.observe(this.mapWrap);
			this.panelWatch.observe(this.panelNode);
		}
		window.addEventListener('resize', later);
		this.fitPanel();
	},

	/* how much of the map the panel over it covers (pixels; 0: beside or under it, folded away) */
	panelPad: function() {
		var p = this.panelNode;
		return p && !this.panelHidden && p.offsetWidth > 0 && window.getComputedStyle(p).position === 'absolute' ? p.offsetWidth + 10 : 0;
	},

	fitPanel: function() {
		var p = this.panelNode, map = this.map, pad, floor = this.atFloor, now;
		if (!this.app || !p)
			return;
		pad = this.panelPad();
		/* (what sits on the map beside the panel keeps 10 pixels off it; the map
		   itself goes up to it: the world ends at the panel, not in a gap before) */
		this.app.style.setProperty('--lf-padr', (pad ? pad + 10 : 0) + 'px');
		if (this.layBack)
			this.layBack();
		if (!map || typeof map.setPadding !== 'function')
			return;
		now = map.getPadding() || {};
		if ((now.right || 0) === pad && !(now.left || now.top || now.bottom))
			return;
		map.setPadding({ top: 0, bottom: 0, left: 0, right: pad });
		this.applyLimits();
		if (this.fitWorld)
			this.fitWorldView(false);
		else if (floor && !this.globe)
			map.jumpTo({ zoom: this.fitZoom() });   /* (zoomed out as far as it goes: still so) */
	},

	/* On a wide screen LuCI's themes keep the page in a narrow column and leave
	   the rest of the window empty: the map page takes that room too (up to
	   WIDE_MAX pixels) - as far as the window goes, nothing would cut it off and
	   nothing else is there (a menu at the side stays clear). The panel grows
	   with it. The other firmwares' pages are as wide as the window already. */
	fitWide: function() {
		var app = this.app, de = document.documentElement, st = app && app.style;
		if (!app || !document.body.contains(app) || app.classList.contains('lf-full') ||
		    document.body.classList.contains('modal-overlay-active'))
			return;
		var was = [ st.getPropertyValue('--lf-wide-l'), st.getPropertyValue('--lf-wide-r') ];
		function set(l, r) {
			st.setProperty('--lf-wide-l', l);
			st.setProperty('--lf-wide-r', r);
		}
		set('0px', '0px');
		var r = app.getBoundingClientRect(), vh = window.innerHeight || de.clientHeight, pad = 24, most = WIDE_MAX;
		/* (not in view: nothing to measure by - as it was) */
		if (!r.width || r.bottom <= 0 || r.top >= vh)
			return set(was[0] || '0px', was[1] || '0px');
		var lo = 0, hi = de.clientWidth, y = (Math.max(r.top, 0) + Math.min(r.bottom, vh)) / 2;
		for (var n = app.parentNode; n && n !== document.body && n.nodeType === 1; n = n.parentNode) {
			if (window.getComputedStyle(n).overflowX !== 'visible') {
				var q = n.getBoundingClientRect();
				lo = Math.max(lo, q.left);
				hi = Math.min(hi, q.right);
			}
		}
		function free(x) {
			var els = document.elementsFromPoint ? document.elementsFromPoint(x, y) : [];
			return els.length > 0 && els.every(function(e) { return e === de || e === document.body || e.contains(app); });
		}
		/* how far the page can grow to one side: up to the window's edge (or what
		   would cut it off), and only as far as nothing else is there */
		function side(room, dir) {
			var edge = dir < 0 ? r.left : r.right, grow = Math.max(0, Math.floor((most - r.width) / 2)), step = 8;
			var far = Math.min(Math.max(0, Math.floor(room)), grow + pad);
			for (var d = step; d < far; d += step) {
				if (!free(edge + dir * d)) {
					far = d - step;
					break;
				}
			}
			room = Math.min(far - pad, grow);
			return room >= 30 ? room : 0;
		}
		set(side(r.left - lo, -1) + 'px', side(hi - r.right, 1) + 'px');
	},

	/* The map takes the height the rest of the page leaves, so the page ends where
	   the window does: with a fixed share of the window (the CSS's 72%) a tall
	   window had a gap under Save & Apply, and in a usual one the page had to be
	   scrolled to see its end. At least 440 pixels. Not on a narrow screen: the
	   panel is under the map there and the page scrolls - the map only gets no
	   taller than it is wide (the world isn't either: in FreshTomato's narrow
	   column, on a tall window, almost half of the map was empty). Nor in
	   Borderless or Full screen (they fill the window themselves). */
	fitTall: function() {
		var app = this.app, st = app && app.style, de = document.documentElement, probe = 5000, box = null, wide;
		if (!app || !document.body.contains(app) || app.classList.contains('lf-full'))
			return;
		/* (a window of the page's is open: the page behind it is not as usual - after it) */
		this.tallWaits = document.body.classList.contains('modal-overlay-active');
		if (this.tallWaits)
			return;
		if (window.innerWidth <= 960 || !this.mapWrap.offsetHeight) {
			st.removeProperty('--lf-maph');
			wide = this.mapWrap.offsetWidth;
			if (window.innerWidth > 700 && wide >= 440 && this.mapWrap.offsetHeight > wide)
				st.setProperty('--lf-maph', wide + 'px');
			return;
		}
		/* with a map much taller than any window, what the page scrolls in - the
		   window, or a box of the theme's next to its menu - is as high inside as
		   the map and everything else together */
		st.setProperty('--lf-maph', probe + 'px');
		for (var n = app.parentElement; n && n !== de && !box; n = n.parentElement)
			if (n.scrollHeight > n.clientHeight + 1 && /auto|scroll/.test(window.getComputedStyle(n).overflowY) &&
			    (n !== document.body || window.getComputedStyle(de).overflowY !== 'visible'))
				box = n;
		box = box || document.scrollingElement || de;
		var tall = Math.floor(box.clientHeight - (box.scrollHeight - this.mapWrap.offsetHeight)) - 1;
		/* (nothing that ends anywhere: the CSS's share of the window) */
		if (tall > window.innerHeight)
			return st.removeProperty('--lf-maph');
		st.setProperty('--lf-maph', Math.max(440, tall) + 'px');
	},

	/* ...again when the rest changes: the toolbar takes a second line, a message
	   comes in above, LuCI adds its buttons at the bottom */
	watchHeight: function() {
		var self = this, queued = false;
		function later() {
			if (queued) return;
			queued = true;
			window.requestAnimationFrame(function() { queued = false; self.fitTall(); });
		}
		if (typeof window.ResizeObserver === 'function') {
			this.heightWatch = new window.ResizeObserver(later);
			[ document.getElementById('maincontent'), document.getElementById('view'), document.getElementById('lf-footer'), this.app ].forEach(function(n) {
				if (n) self.heightWatch.observe(n);
			});
		}
		this.fitTall();
	},

	setPanel: function(show, initial) {
		var self = this;
		this.panelHidden = !show;
		if (!initial)
			store('nopanel', this.panelHidden);
		this.app.classList.toggle('lf-nopanel', this.panelHidden);
		this.panelButton.classList.toggle('lf-on', !this.panelHidden);
		if (this.panelTab) {
			this.panelTab.textContent = this.panelHidden ? '\u25c2 ' + _('Panel') : '\u25b8';
			this.panelTab.title = this.panelHidden ? _('Show the panel') : _('Fold the panel away');
			this.panelTab.setAttribute('aria-expanded', String(!this.panelHidden));
		}
		this.fitPanel();
		window.setTimeout(function() { if (self.map) self.map.resize(); self.fitPanel(); }, 60);
	},

	/* Escape in one of LobbyFence's windows does what its Cancel / Close does. (LuCI by itself
	   presses the first button it finds in it - any button; older LuCI and the other routers' page
	   nothing.) An open list of choices closes first */
	onWindowKey: function(ev) {
		var t = ev.target, b;
		if (ev.key !== 'Escape' || ev.isComposing || !document.body.classList.contains('modal-overlay-active') ||
		    (t && t.getAttribute && t.getAttribute('aria-expanded') === 'true'))
			return;
		b = document.querySelector('.modal [data-modal-cancel]');
		if (!b)
			return;
		ev.preventDefault();
		ev.stopPropagation();
		b.click();
	},

	onKey: function(ev) {
		var t = ev.target || {}, typing = (/^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName || '') && !/^(checkbox|radio|button)$/.test(t.type || '')) || t.isContentEditable;
		var modal = document.body.classList.contains('modal-overlay-active') || document.getElementById('modal');
		if (ev.key === 'Backspace' && !typing && !modal && this.drawMode === 'polygon' && this.draft.length) {
			ev.preventDefault();
			this.undoDraftPoint();
			return;
		}
		if ((ev.key === 'Delete' || ev.key === 'Backspace') && !typing && !modal && !this.drawMode && this.homePopup) {
			ev.preventDefault();
			this.removeHome();
			return;
		}
		if ((ev.key === 'Delete' || ev.key === 'Backspace') && !typing && !modal && !this.drawMode && this.selected) {
			ev.preventDefault();
			this.deleteSelected();
			return;
		}
		if (ev.key === 'Escape' && !modal) {
			if (this.viewMenu && this.viewMenu.style.display !== 'none')
				this.toggleViewMenu(false);
			else if (this.drawMode)
				this.setDrawMode(null);
			else if (this.homePopup)
				this.closeHomePopup();
			else if (this.popup)
				this.popup.remove();
			else if (this.selected)
				this.select(null);
			else if (this.full && !this.nativeFull)
				this.setFull(false);
			else if (this.borderless && !this.full && !typing)
				this.setBorderless(false);
		}
		else if (ev.key === 'Enter' && this.drawMode === 'polygon' && this.draft.length >= 3) {
			ev.preventDefault();
			this.finishPolygon();
		}
	},

	/* -------------------------------------------------------- map */

	initMap: function() {
		var self = this, ml = this.ml, triedFallback = false;

		try {
			this.map = new ml.Map({
				container: this.mapNode,
				style: this.styleFor(),
				center: [ 10, 30 ],
				zoom: 1.2,
				minZoom: 0,
				renderWorldCopies: this.endless,
				/* Let coarser tiles finish while zooming in so they can cover slow detail. */
				cancelPendingTileRequestsWhileZooming: false,
				attributionControl: { compact: true },
				/* (MapLibre's 4096 made a map wider than that blurred: a 5K screen's) */
				maxCanvasSize: [ 8192, 8192 ],
				fadeDuration: this.globe ? 0 : LABEL_FADE,
				dragRotate: false,
				pitchWithRotate: false,
				/* phones / tablets: one finger moves the map, two fingers zoom; the page
				   scrolls with a swipe beside the map (toolbar, panel - the map is kept
				   under 2/3 of the screen for that) */
				cooperativeGestures: false
			});
		}
		catch (err) {
			return this.showMapError(err);
		}

		this.fineRatio = undefined;
		this.sharpen();
		this.map.once('idle', function() {
			if (self.map && self.fineRatio && frameTime(self.map) > SLOW_FRAME) {
				self.slowGl = true;
				self.sharpen();
			}
		});
		this.map.touchZoomRotate.disableRotation();
		/* no tilting: two fingers sliding up together would tip the map over */
		if (this.map.touchPitch) this.map.touchPitch.disable();
		/* (for the page tests: the map behind this element) */
		try { Object.defineProperty(this.mapNode, 'lfMap', { value: this.map, configurable: true }); } catch (e) {}
		/* (top-left: the panel and its tab are at the top right) */
		this.map.addControl(new ml.NavigationControl({ showCompass: false }), 'top-left');
		this.fitPanel();

		this.map.on('error', function(ev) {
			noteError('map', (ev && ev.error && ev.error.message) || 'map error');
			if (self.styleReady)
				return;
			/* basemap unreachable before it ever loaded: fall back to raster OSM */
			if (!triedFallback) {
				triedFallback = true;
				self.baseStyle = null;
				self.map.setStyle(self.styleFor(), { diff: false });
			}
			else {
				self.showMapError(new Error(_('map tiles unreachable')));
			}
		});

		this.map.on('style.load', function() {
			var first = !self.styleReady;
			useCachedMapTiles(self.map);
			self.styleReady = true;
			self.message.style.display = 'none';
			self.addLayers();
			if (first) {
				self.bindLayerEvents();
				/* (the limits first: MapLibre's own ones keep the world as tall as the map,
				   and with no panel over it - on a phone, in ASUS's page - nothing had set
				   ours yet: Fit left the sides of the world out until the next resize) */
				self.applyLimits();
				self.restoreView();
			}
			self.applyProjection();
			self.applyLimits();
			self.applyBorders();
			self.applyLabels();
			self.applyStates();
			self.drawHome();
			self.drawRegions();
			self.drawDraft();
			self.drawServers();
			self.placeRim();
		});

		this.map.on('click', function(ev) {
			if (!self.zone)
				return;
			if (self.swallowClickUntil && Date.now() < self.swallowClickUntil) {
				self.swallowClickUntil = 0;
				return;
			}
			if (self.drawMode === 'circle') {
				self.circles[self.zone].push({ lat: ev.lngLat.lat, lon: wrapLon(ev.lngLat.lng), r: DEFAULT_RADIUS_KM });
				self.setDrawMode(null);
				self.selected = { kind: 'circle', idx: self.circles[self.zone].length - 1 };
				self.regionsChanged();
			}
			else if (self.drawMode === 'polygon') {
				self.addDraftPoint(ev);
			}
			else if (self.selected && !(self.finishedAt && Date.now() - self.finishedAt < 600) &&
			         !(ev.originalEvent && ev.originalEvent.target && ev.originalEvent.target.closest && ev.originalEvent.target.closest('.maplibregl-marker')) &&
			         !(self.byFinger(ev) && self.serverNear(ev.point)) &&
			         !(self.map.queryRenderedFeatures && ev.point &&
			         self.map.queryRenderedFeatures(ev.point, { layers: [ 'lf-circle-fill' ].concat(SERVER_DOTS) }).length)) {
				self.select(null);
			}
		});
		this.map.on('dblclick', function(ev) {
			if (self.drawMode === 'polygon') {
				if (ev.preventDefault) ev.preventDefault();
				if (self.draft.length >= 3)
					self.finishPolygon();
			}
		});
		this.map.on('mousemove', function(ev) {
			if (self.drawMode === 'polygon' && self.draft.length) {
				var prev = self.draft[self.draft.length - 1], c = [ ev.lngLat.lng, ev.lngLat.lat ];
				while (c[0] - prev[0] > 180) c[0] -= 360;
				while (c[0] - prev[0] < -180) c[0] += 360;
				self.cursor = c;
				self.drawDraft();
			}
		});

		/* Fit stays in effect until the user moves the map themselves */
		this.map.on('moveend', function(ev) {
			if (ev && ev.originalEvent) {
				self.fitWorld = false;
				self.viewBack = true;
			}
			/* zoomed out as far as it goes (kept so when the map area changes size) */
			self.atFloor = typeof self.map.getMinZoom === 'function' && self.map.getZoom() <= self.map.getMinZoom() + 0.02;
			self.saveView();
			self.placeRim();
		});
		this.map.on('movestart', function(ev) {
			if (ev && ev.originalEvent)
				self.placeRim(true);
		});
		/* the map area changed size (borderless, panel, full screen, window):
		   the limits depend on it - apply them at once, not on the next move */
		this.map.on('resize', function() {
			var floor = self.atFloor;
			self.sharpen();
			self.applyLimits();
			if (self.fitWorld)
				self.fitWorldView(false);
			else if (floor && !self.globe)
				self.map.jumpTo({ zoom: self.fitZoom() });
		});
	},

	bindLayerEvents: function() {
		var self = this;

		/* a finger's tap: the server nearest to it, a finger's width around - a dot is
		   only 12 pixels across, and a tap just beside one inside a circle went to the
		   circle. No server there: the shape under the finger is selected */
		this.map.on('touchstart', function() { self.touchedAt = Date.now(); });
		this.map.on('click', function(ev) {
			var f, o = ev.originalEvent || {};
			if (!self.byFinger(ev) || self.drawMode)
				return;
			f = self.serverNear(ev.point);
			if (f) {
				o.lfServer = true;
				self.openServerDot(f);
				return;
			}
			if (self.map.getLayer('lf-home') && self.map.queryRenderedFeatures(ev.point, { layers: [ 'lf-home' ] }).length)
				return;
			if (self.tapShape && Date.now() - self.tapShape.at < 1000 && !(o.target && o.target.closest && o.target.closest('.maplibregl-marker')))
				self.select(self.tapShape.kind, self.tapShape.idx);
			self.tapShape = null;
		});
		SERVER_DOTS.forEach(function(id) {
			self.map.on('click', id, function(ev) {
				if (self.drawMode || !ev.features || !ev.features.length || (ev.originalEvent && ev.originalEvent.lfServer))
					return;
				self.openServerDot(ev.features[0]);
			});
			self.map.on('mouseenter', id, function() { if (!self.drawMode) self.map.getCanvas().style.cursor = 'pointer'; });
			self.map.on('mouseleave', id, function() { self.map.getCanvas().style.cursor = self.drawMode ? 'crosshair' : ''; });
		});
		this.map.on('mousedown', 'lf-circle-fill', function(ev) { self.startShapeDrag(ev); });
		this.map.on('click', 'lf-home', function(ev) {
			if (self.drawMode) return;
			if (ev.originalEvent && ev.originalEvent.lfServer) return;   /* (a server beside the pin was tapped) */
			if (ev.originalEvent) ev.originalEvent.lfHome = true;
			self.openHomePopup();
		});
		this.map.on('mouseenter', 'lf-home', function() { if (!self.drawMode) self.map.getCanvas().style.cursor = 'pointer'; });
		this.map.on('mouseleave', 'lf-home', function() { self.map.getCanvas().style.cursor = self.drawMode ? 'crosshair' : ''; });
		this.map.on('touchstart', 'lf-circle-fill', function(ev) {
			if (!ev.points || ev.points.length === 1)
				self.startShapeDrag(ev);
		});
		this.map.on('mouseenter', 'lf-circle-fill', function() { if (!self.drawMode) self.map.getCanvas().style.cursor = 'move'; });
		this.map.on('mouseleave', 'lf-circle-fill', function() { self.map.getCanvas().style.cursor = self.drawMode ? 'crosshair' : ''; });
	},

	/* a click made by a finger (a mouse can hit a small dot, and means what it points at) */
	byFinger: function(ev) {
		var o = ev.originalEvent;
		return !!(o && ev.point) && (o.pointerType ? o.pointerType === 'touch' : Date.now() - (this.touchedAt || 0) < 1000);
	},

	openServerDot: function(f) {
		var ips = f.properties.spot ? this.serversAt(f.properties.spot) : [];
		this.openPopup(f.geometry.coordinates, ips.length ? ips : String(f.properties.ips).split(' '), f.properties.cc);
	},

	/* the server dot nearest to a finger at a point of the map: the one it is on, or
	   the closest whose edge is within TAP_REACH pixels */
	serverNear: function(pt) {
		var self = this, map = this.map, best = null, near = Infinity;
		map.queryRenderedFeatures([ [ pt.x - TAP_REACH, pt.y - TAP_REACH ], [ pt.x + TAP_REACH, pt.y + TAP_REACH ] ],
			{ layers: SERVER_DOTS.filter(function(id) { return map.getLayer(id); }) }).forEach(function(f) {
			var c = f.geometry.coordinates, lng = map.unproject([ pt.x, pt.y ]).lng, shift = SLOT_SHIFT[+f.properties.slot || 0], n = +f.properties.count || 1;
			/* (on an endless map: the copy of the world under the finger) */
			var q = map.project([ self.globe ? c[0] : c[0] + 360 * Math.round((lng - c[0]) / 360), c[1] ]);
			var d = Math.max(0, Math.sqrt(Math.pow(q.x + shift[0] - pt.x, 2) + Math.pow(q.y + shift[1] - pt.y, 2)) - (n > 1 ? Math.min(15, 7 + 1.6 * Math.sqrt(n)) : 6) / 2);
			if (d < near) { near = d; best = f; }
		});
		return best;
	},

	addLayers: function() {
		var map = this.map, t = this.theme(), o = t.overlay, empty = { type: 'FeatureCollection', features: [] };

		/* (tolerance: MapLibre leaves out points of a line it thinks nobody sees,
		   but far zoomed out a circle got corners from it) */
		[ 'lf-circles', 'lf-edges', 'lf-draft', 'lf-servers' ].forEach(function(id) {
			if (!map.getSource(id))
				map.addSource(id, { type: 'geojson', data: empty, tolerance: 0.1 });
		});

		if (!map.getLayer('lf-circle-fill'))
			map.addLayer({ id: 'lf-circle-fill', type: 'fill', source: 'lf-circles',
				/* see-through blue; a little stronger while a shape is selected for editing.
				   No anti-aliasing: the edge layer draws the outline, and a big circle is cut
				   into pieces (at the antimeridian, over a pole) whose seams it would show */
				paint: { 'fill-color': o.circle, 'fill-antialias': false,
					'fill-opacity': [ 'case', [ '==', [ 'get', 'sel' ], 1 ], 0.22, 0.1 ] } });
		if (!map.getLayer('lf-circle-line'))
			map.addLayer({ id: 'lf-circle-line', type: 'line', source: 'lf-edges',
				paint: { 'line-color': [ 'case', [ '==', [ 'get', 'sel' ], 1 ], o.circleSel || o.circle, o.circle ],
					'line-width': [ 'case', [ '==', [ 'get', 'sel' ], 1 ], 3.5, 2 ] } });
		if (!map.getLayer('lf-draft-line'))
			map.addLayer({ id: 'lf-draft-line', type: 'line', source: 'lf-draft',
				filter: [ '==', [ 'geometry-type' ], 'LineString' ],
				paint: { 'line-color': o.circle, 'line-width': this.coarse() ? 3 : 2.5 } });
		if (!map.getLayer('lf-draft-pts'))
			map.addLayer({ id: 'lf-draft-pts', type: 'circle', source: 'lf-draft',
				filter: [ '==', [ 'geometry-type' ], 'Point' ],
				paint: { 'circle-radius': [ 'case', [ '==', [ 'get', 'first' ], 1 ], this.coarse() ? 11 : 7, this.coarse() ? 6 : 4 ],
					'circle-color': o.circle, 'circle-stroke-color': t.dark ? '#000000' : '#ffffff', 'circle-stroke-width': [ 'case', [ '==', [ 'get', 'first' ], 1 ], 2.5, 1 ] } });
		/* the dots: bigger where there are more servers (with their number on them),
		   side by side where kinds meet at one place (SERVER_DOTS) */
		SERVER_DOTS.forEach(function(id, slot) {
			if (map.getLayer(id))
				return;
			map.addLayer({ id: id, type: 'circle', source: 'lf-servers', filter: [ '==', [ 'get', 'slot' ], slot ],
				paint: {
					'circle-radius': [ 'case', [ '>', [ 'get', 'count' ], 1 ], [ 'min', 15, [ '+', 7, [ '*', 1.6, [ 'sqrt', [ 'get', 'count' ] ] ] ] ], 6 ],
					'circle-color': [ 'match', [ 'get', 'state' ], 'in', o.allowed, o.blocked ],
					'circle-opacity': [ 'coalesce', [ 'get', 'fade' ], 0.9 ],
					'circle-translate': SLOT_SHIFT[slot],
					/* a thick ring marks servers you allowed or blocked yourself */
					'circle-stroke-color': [ 'case', [ '==', [ 'get', 'manual' ], '' ], t.dark ? '#000000' : '#ffffff', t.ui.accent ],
					'circle-stroke-width': [ 'case', [ '==', [ 'get', 'manual' ], '' ], 1, 3 ]
				} });
		});
		/* how many servers a dot stands for, on the dot (2 or more) - in the map's own
		   bold type (a map without its type - the plain fallback map - shows none) */
		var st = map.getStyle && map.getStyle(), font = null;
		((st && st.layers) || []).forEach(function(l) {
			var f = l.type === 'symbol' && l.layout && l.layout['text-font'];
			if (Array.isArray(f) && (!font || (/bold/i.test(f.join(' ')) && !/bold/i.test(font.join(' ')))))
				font = f;
		});
		if (font && st.glyphs && !map.getLayer('lf-servers-n'))
			map.addLayer({ id: 'lf-servers-n', type: 'symbol', source: 'lf-servers', filter: [ '>', [ 'get', 'count' ], 1 ],
				layout: { 'text-field': [ 'to-string', [ 'get', 'count' ] ], 'text-font': font, 'text-size': 12,
					/* (SLOT_SHIFT's pixels in letter heights) */
					'text-offset': [ 'match', [ 'get', 'slot' ], 1, [ 'literal', [ -0.833, 0 ] ], 2, [ 'literal', [ 0.833, 0 ] ], 3, [ 'literal', [ 0, -1.25 ] ], [ 'literal', [ 0, 0 ] ] ],
					'text-allow-overlap': true, 'text-ignore-placement': true },
				paint: { 'text-color': [ 'match', [ 'get', 'state' ], 'in', inkOn(o.allowed), inkOn(o.blocked) ], 'text-opacity': [ 'coalesce', [ 'get', 'fade' ], 0.9 ] } });
		/* the bars of placeRim (on top: what comes first keeps its place) */
		if (typeof map.unproject === 'function' && !map.getLayer('lf-rim')) {
			[ [ 'lf-rim-h', RIM_BAR, 1 ], [ 'lf-rim-v', 1, RIM_BAR ] ].forEach(function(b) {
				if (!map.hasImage(b[0]))
					map.addImage(b[0], { width: b[1], height: b[2], data: new Uint8Array(b[1] * b[2] * 4) });
			});
			map.addSource('lf-rim', { type: 'geojson', data: empty });
			map.addLayer({ id: 'lf-rim', type: 'symbol', source: 'lf-rim',
				layout: { 'icon-image': [ 'get', 'bar' ], 'icon-allow-overlap': true, 'icon-padding': 0 } });
			this.rimAt = '';
		}
	},

	/* A name cut in two by the edge of the map (or by the panel) tells nobody
	   anything. Names keep off each other on the map: see-through bars along its
	   edges make them keep off these too, so they show whole or not at all. The
	   bars are put in place each time the map has come to rest (off: while the
	   user moves it, names come and go at the edges as usual). */
	placeRim: function(off) {
		var self = this, map = this.map, src = map && this.styleReady && typeof map.unproject === 'function' && map.getSource('lf-rim');
		var v, a, b, key, world, list = [], i;
		if (!src)
			return;
		off = off || this.globe;
		v = this.viewSize();
		/* (what the map itself says is at two of its corners: the page can have
		   its new size already while the map still has the old one) */
		a = map.unproject([ 0, 0 ]);
		b = map.unproject([ v.W, v.H ]);
		key = off ? '' : [ v.W, v.H, a.lng, a.lat, b.lng, b.lat, this.endless ].join();
		if (key === this.rimAt)
			return;
		this.rimAt = key;
		world = 512 * Math.pow(2, map.getZoom());
		function bar(img, x, y) {
			var p = map.unproject([ x, y ]), lng = p.lng, past = (Math.abs(lng) - 180) * world / 360;
			/* past the world's end there is no name, and the bar would come out on
			   its other side (a hair past it, as with Fit: at its very end) */
			if (past > 0 && past <= 2 * RIM_OUT && !self.endless)
				lng = lng < 0 ? -180 : 179.96;
			if ((self.endless || Math.abs(lng) <= 180) && Math.abs(p.lat) < 85.05)
				list.push({ type: 'Feature', properties: { bar: img }, geometry: { type: 'Point', coordinates: [ lng, p.lat ] } });
		}
		if (!off) {
			for (i = RIM_BAR / 2; i < v.W + RIM_BAR / 2; i += RIM_BAR) {
				bar('lf-rim-h', i, -RIM_OUT);
				bar('lf-rim-h', i, v.H + RIM_OUT);
			}
			/* (an endless map narrower than its window shows the same place twice: no bars across its middle) */
			for (i = RIM_BAR / 2; i < v.H + RIM_BAR / 2 && !(this.endless && world < v.W); i += RIM_BAR) {
				bar('lf-rim-v', -RIM_OUT, i);
				bar('lf-rim-v', v.W + RIM_OUT, i);
			}
		}
		src.setData({ type: 'FeatureCollection', features: list });
	},

	/* ----------------------------------------------------- camera */

	/* Camera limits (the flat map): zoomed out as far as it goes, all of the
	   world is in view, which is Fit's view too - on every map style and every
	   firmware's page. A map wider than the world is tall has sea at its sides.
	   With "Fill the width" (View > Map size) the world fills the map from side
	   to side instead: a wide map has no room for all of it from top to bottom
	   then, Antarctica and the far north are a drag away (FIT_LANDS) - only one
	   far wider than tall leaves sea at the sides (FIT_LEAST). A world bigger
	   than the map never shows empty space at its edges. All of it in the part
	   of the map in view: the panel over the map covers the rest (viewSize).
	   The globe: MapLibre's own limits. */

	/* the part of the map in view: all of it, less what the panel covers (the
	   map's padding - before there is a map, what will be) */
	viewSize: function() {
		var node = this.mapNode, W = node ? node.clientWidth : 0, H = node ? node.clientHeight : 0;
		var pad = !this.map ? { right: this.panelPad() } : typeof this.map.getPadding === 'function' ? this.map.getPadding() : null;
		if (pad) {
			W -= (pad.left || 0) + (pad.right || 0);
			H -= (pad.top || 0) + (pad.bottom || 0);
		}
		return { W: Math.max(0, W), H: Math.max(0, H) };
	},

	/* the zoom where all of the world just fits the part in view - or, with "Fill
	   the width" (`fill`, the current setting without it), just fills it from side
	   to side (-2 at the least) */
	fitZoom: function(fill) {
		var v = this.viewSize(), W = v.W, H = v.H;
		var least = (fill === undefined ? this.fill : fill) ? FIT_LEAST : mercY(WORLD_BOUNDS[1][1]) - mercY(WORLD_BOUNDS[0][1]);
		/* (the world is 512 * 2^zoom pixels wide, 2 pi in Mercator units. A hair
		   more than the width: rounding never leaves a line at the edges) */
		return (W > 0 && H > 0) ? Math.max(-2, Math.log(Math.min(W * 1.0015, H * 2 * Math.PI / least) / 512) / Math.LN2) : -2;
	},

	/* sea at the sides of the world, zoomed out: a map wider than the world is
	   tall (with "Fill the width": far wider) */
	seaAtSides: function() {
		return 512 * Math.pow(2, this.fitZoom()) < this.viewSize().W - 1;
	},

	/* Fit's top and bottom (Mercator units) for a map that shows this much of
	   the world from top to bottom */
	fitRows: function(tall) {
		var top = mercY(WORLD_BOUNDS[1][1]), low = mercY(WORLD_BOUNDS[0][1]), south = mercY(FIT_LANDS[0]), north = mercY(FIT_LANDS[1]);
		if (tall >= top - low)
			return [ top, low ];                              /* all of it */
		if (tall >= top - south)
			return [ top, top - tall ];                       /* less of Antarctica */
		if (tall >= north - south)
			return [ south + tall, south ];                   /* less of the far north */
		return [ north * tall / (north - south), south * tall / (north - south) ];
	},

	/* (a hair below: the camera at Fit counts as zoomed out all the way) */
	floorZoom: function() { return Math.floor(this.fitZoom() * 1000) / 1000; },

	/* Put the limits in force now and apply them to the camera AT ONCE.
	   MapLibre only checks them on the next move: after switching the endless
	   map off, or a size change, the world stayed half off-screen with an empty
	   strip (or too small / too big) until you zoomed. */
	applyLimits: function() {
		var map = this.map, on;
		if (!map || typeof map.setTransformConstrain !== 'function')
			return;
		on = !this.globe;
		map.setMinZoom(on ? this.floorZoom() : 0);
		/* (a change of the constraint makes MapLibre check the camera right away;
		   it is also lost when the projection changes) */
		map.setTransformConstrain(this.passFn);
		map.setTransformConstrain(on ? this.constrainFn : null);
		this.applyFades();   /* (whether sea shows at the sides depends on the size) */
		this.sizeNames();
	},

	/* the flat map's limits: no further out than Fit; a world smaller than the
	   part in view stays centred in it (the sea around it), a bigger one never
	   shows empty space at its edges */
	constrainView: function(lngLat, zoom) {
		var map = this.map, ml = this.ml, v = this.viewSize(), W = v.W, H = v.H;
		var lng = lngLat.lng, lat = Math.max(-85.0511, Math.min(85.0511, lngLat.lat)), ws, x, y, n, top, low, far;
		zoom = Math.max(map ? map.getMinZoom() : -2, Math.min(map ? map.getMaxZoom() : 22, +zoom));
		if (!(W > 0 && H > 0))
			return { center: new ml.LngLat(lng, lat), zoom: zoom };
		zoom = Math.max(zoom, this.floorZoom());
		ws = 512 * Math.pow(2, zoom);
		y = (1 - mercY(lat) / Math.PI) / 2 * ws;
		/* (a map taller than the whole world - roughly square beside the panel
		   on OpenWrt's page: the world at the bottom, the room left over above
		   it - against the Arctic sea, in the sea's colour - not a strip of sea
		   under Antarctica's land) */
		top = H / 2;
		low = ws - H / 2;
		if (!this.fill && ws > H) {
			/* (all of the world in view: Fit's rows when zoomed out as far as it goes,
			   from wherever that was - half a zoom step further in, up to the poles) */
			far = Math.max(0, 1 - (zoom - this.floorZoom()) / 0.5);
			x = far * (1 - mercY(WORLD_BOUNDS[1][1]) / Math.PI) / 2 * ws;
			n = far * (1 + mercY(WORLD_BOUNDS[0][1]) / Math.PI) / 2 * ws;
			if (top + x <= low - n + 1) {
				top += x;
				low = Math.max(top, low - n);
			}
		}
		y = ws <= H ? low : Math.max(top, Math.min(low, y));
		n = Math.PI * (1 - 2 * y / ws);
		lat = toDeg(Math.atan(0.5 * (Math.exp(n) - Math.exp(-n))));
		if (!this.endless) {
			x = (lng + 180) / 360 * ws;
			x = ws <= W ? ws / 2 : Math.max(W / 2, Math.min(ws - W / 2, x));
			lng = x / ws * 360 - 180;
		}
		return { center: new ml.LngLat(lng, lat), zoom: zoom };
	},

	/* a circle's edge handle pulled to the map's very side, the circle about as
	   wide as the world: the same as off the map's side (zoomed out, the world
	   ends where the map does) */
	pulledOut: function(c, p, r) {
		var x = this.map && this.mapNode && typeof this.map.project === 'function' ? this.map.project(p).x : NaN;
		return !this.globe && (x <= 10 || x >= this.mapNode.clientWidth - 10) && r >= 0.9 * Math.PI * EARTH_KM * Math.cos(toRad(c.lat));
	},

	/* Fit's camera: all of the world in the part of the map in view - or from side
	   to side of it, and as much from top to bottom as there is room for (fitRows) */
	fitCamera: function() {
		var v = this.viewSize(), zoom = this.fitZoom(), rows;
		if (!(v.W > 0 && v.H > 0))
			return null;
		rows = this.fitRows(v.H / (512 * Math.pow(2, zoom)) * 2 * Math.PI);
		return { center: [ 0, toDeg(Math.atan(Math.sinh((rows[0] + rows[1]) / 2))) ], zoom: zoom };
	},

	fitWorldView: function(animate) {
		var cam;
		this.fitWorld = true;
		if (this.map) {
			/* (no camera limits of our own in this MapLibre: its fitBounds, which it limits itself) */
			cam = (this.globe || typeof this.map.setTransformConstrain !== 'function') ? null : this.fitCamera();
			if (!cam)
				this.map.fitBounds(WORLD_BOUNDS, { padding: 8, duration: animate ? 400 : 0 });
			else if (animate)
				this.map.easeTo({ center: cam.center, zoom: cam.zoom, duration: 400 });
			else
				this.map.jumpTo(cam);
		}
		this.saveView();
	},

	saveView: function() {
		var c;
		this.fitButton.classList.toggle('lf-on', !!this.fitWorld);
		/* (not before the last view is back, or the user moved the map: a page that
		   changed size while the map was still loading put its start view in its place) */
		if (!this.map || !this.viewBack)
			return;
		c = this.map.getCenter();
		store('view', { fit: !!this.fitWorld, floor: !!this.atFloor, center: [ c.lng, c.lat ], zoom: this.map.getZoom() });
	},

	/* keep the camera the user left - also across Save & Apply page reloads
	   (zoomed out as far as it goes stays so, also in a window of another size) */
	restoreView: function() {
		var v = store('view');
		if (this.viewBack) {
			/* (Fit pressed, or the map moved, while it was still loading: that stays) */
			if (this.fitWorld)
				this.fitWorldView(false);
			return;
		}
		this.viewBack = true;
		if (v && !v.fit && v.center && isFinite(v.zoom)) {
			this.fitWorld = false;
			this.fitPanel();
			this.map.jumpTo({ center: v.center, zoom: v.floor && !this.globe ? this.fitZoom() : v.zoom });
			this.saveView();
		}
		else {
			this.fitWorldView(false);
		}
	},

	flyTo: function(center, zoom) {
		if (!this.map)
			return;
		this.fitWorld = false;
		this.viewBack = true;
		this.map.flyTo({ center: center, zoom: Math.max(this.map.getZoom(), zoom) });
	},

	fitTo: function(bounds) {
		if (!this.map)
			return;
		this.fitWorld = false;
		this.viewBack = true;
		this.map.fitBounds(bounds, { padding: 40, maxZoom: 7 });
	},

	/* --------------------------------------------------- view menu */

	toggleViewMenu: function(open) {
		var self = this, show = open === undefined ? this.viewMenu.style.display === 'none' : !!open;
		function item(label, hint, on, fn) {
			var box = E('input', { 'type': 'checkbox', 'change': function() { fn(this.checked); } });
			box.checked = !!on;
			return E('label', { 'class': 'lf-mitem', 'title': hint }, [ box, E('span', {}, label) ]);
		}
		if (!show) {
			this.viewMenu.style.display = 'none';
			this.viewButton.classList.remove('lf-on');
			return;
		}
		this.viewMenu.innerHTML = '';
		/* how the map is sized. (Not on the globe, which always shows as a whole, and not
		   where both are the same: on a phone held upright all of the world fills the width) */
		if (!this.globe && this.map && typeof this.map.setTransformConstrain === 'function' && Math.abs(this.fitZoom(true) - this.fitZoom(false)) > 0.02)
			this.viewMenu.appendChild(E('div', { 'class': 'lf-msize', 'role': 'radiogroup', 'aria-label': _('Map size') }, [ E('div', { 'class': 'lf-mhead' }, _('Map size')) ].concat([
				[ false, _('Whole world'), _('All of the world is in view, Antarctica too. A wide map has empty sea at its sides.') ],
				[ true, _('Fill the width'), _('The world fills the map from side to side. A wide map cuts off Antarctica and the far north - drag it up or down to see them.') ]
			].map(function(o) {
				var radio = E('input', { 'type': 'radio', 'name': 'lf-mapsize', 'change': function() { if (this.checked) self.setMapSize(o[0]); } });
				radio.checked = self.fill === o[0];
				return E('label', { 'class': 'lf-mitem', 'title': o[2] }, [ radio, E('span', {}, o[1]) ]);
			}))));
		this.viewMenu.appendChild(item(_('Borderless'), _('The map fills the browser window without a frame - Esc to leave'),
			this.borderless, function(on) { self.setBorderless(on); }));
		this.viewMenu.appendChild(item(_('Endless map'), _('Keep scrolling left or right forever - the world repeats instead of ending at the edge'),
			this.endless, function(on) { self.setEndless(on); }));
		this.viewMenu.appendChild(item(_('Country borders'), _('Show the lines between countries'),
			this.borders, function(on) { self.setBorders(on); }));
		this.viewMenu.appendChild(item(_('Place names'), _('Names of countries, cities, seas and so on - switch off for a plain map'),
			this.labels, function(on) { self.setLabels(on); }));
		this.viewMenu.appendChild(item(_('States'), _('The lines between states and provinces, and each one\'s short name (NY, CA, ON, NSW, SP ...) while Place names is on'),
			this.states, function(on) { self.setStates(on); }));
		if (this.home())
			this.viewMenu.appendChild(item(_('Home pin'), _('Show your home location on the map'),
				this.homePin(), function(on) { self.setHomePin(on); }));
		var ico = E('span', { 'class': 'lf-house-ico' });
		ico.innerHTML = pinSvg(homeColor(this.theme()), 13, false);
		this.viewMenu.appendChild(E('button', { 'class': 'lf-mbtn', 'type': 'button',
			'title': _('Your location by ZIP code or place name: how far away each server is, and circles around it'),
			'click': function(ev) { ev.preventDefault(); self.toggleViewMenu(false); self.openHome(); } },
			[ ico, E('span', {}, _('Home location…')) ]));
		this.viewMenu.style.display = '';
		this.viewButton.classList.add('lf-on');
	},

	saveViewOpts: function() {
		store('viewopts', { endless: this.endless, borders: this.borders, borderless: this.borderless, labels: this.labels, states: this.states,
			size: this.fill ? 'fill' : 'whole' });
	},

	/* all of the world in view, or the world from side to side (shown at once) */
	setMapSize: function(fill) {
		this.fill = !!fill;
		this.saveViewOpts();
		this.applyLimits();
		if (this.layBack)
			this.layBack();
		if (!this.globe) {
			this.viewBack = true;
			this.fitWorldView(false);
		}
	},

	setBorderless: function(on, initial) {
		var self = this;
		this.borderless = !!on;
		if (!initial)
			this.saveViewOpts();
		this.app.classList.toggle('lf-borderless', this.borderless);
		this.app.classList.toggle('lf-full', this.full || this.borderless);
		this.updateFullPage();
		this.updateTouchGestures();
		window.setTimeout(function() { self.fitWide(); self.fitTall(); if (self.map) self.map.resize(); }, 60);
	},

	setEndless: function(on) {
		this.endless = !!on;
		this.saveViewOpts();
		if (this.map && typeof this.map.setRenderWorldCopies === 'function')
			this.map.setRenderWorldCopies(this.endless);
		this.applyLimits();   /* (the limits depend on it: applied now, not on the next move) */
		this.placeRim();
	},

	setBorders: function(on) {
		this.borders = !!on;
		this.saveViewOpts();
		this.applyBorders();
	},

	/* hide or show the basemap's border lines (never our own lf- layers) */
	applyBorders: function() {
		var self = this, st = this.map && this.styleReady && this.map.getStyle && this.map.getStyle();
		if (!st || !st.layers)
			return;
		st.layers.forEach(function(l) {
			if (l.type === 'line' && !/^lf-/.test(l.id) && /boundary|admin|border/.test(String(l.id).toLowerCase()))
				self.map.setLayoutProperty(l.id, 'visibility', self.borders ? 'visible' : 'none');
		});
	},

	setStates: function(on) {
		this.states = !!on;
		this.saveViewOpts();
		this.applyStates();
	},

	/* our state lines and short names on or off; with them on, the basemap's own
	   (long) state names make way. The short names are names: with Place names
	   off they are hidden too, only the lines stay */
	applyStates: function() {
		var self = this, st = this.map && this.styleReady && this.map.getStyle && this.map.getStyle();
		if (!st || !st.layers)
			return;
		st.layers.forEach(function(l) {
			if (l.id === 'lf-state-lines')
				self.map.setLayoutProperty(l.id, 'visibility', self.states ? 'visible' : 'none');
			else if (l.id === 'lf-state-labels' || l.id === 'lf-state-full')
				self.map.setLayoutProperty(l.id, 'visibility', self.states && self.labels ? 'visible' : 'none');
			else if (l.id === 'lf-state-extra') {
				self.map.setLayoutProperty(l.id, 'visibility', self.labels ? 'visible' : 'none');
				self.map.setLayoutProperty(l.id, 'text-field', [ 'get', self.states ? 'abbr' : 'name' ]);
			}
			else if (l.type === 'symbol' && !/^lf-/.test(l.id) && /state/.test(String(l.id).toLowerCase()))
				self.map.setLayoutProperty(l.id, 'visibility', self.labels && !self.states ? 'visible' : 'none');
		});
	},

	setLabels: function(on) {
		this.labels = !!on;
		this.saveViewOpts();
		this.applyLabels();
		this.applyStates();
	},

	/* hide or show every name on the basemap (its text layers, our Antarctica
	   label) - never LobbyFence's own layers (server dots, regions, home pin) */
	applyLabels: function() {
		var self = this, st = this.map && this.styleReady && this.map.getStyle && this.map.getStyle();
		if (!st || !st.layers)
			return;
		st.layers.forEach(function(l) {
			if (l.type === 'symbol' && (!/^lf-/.test(l.id) || /^lf-label-/.test(l.id)))
				self.map.setLayoutProperty(l.id, 'visibility', self.labels ? 'visible' : 'none');
		});
	},

	setGlobe: function(on) {
		var self = this, whole = this.fitWorld || this.atFloor;
		this.globe = !!on;
		store('globe', this.globe);
		this.applyProjection();
		this.applyLimits();
		if (this.regionSec)
			this.renderRegions();   /* (the note on big circles is for the globe) */
		/* (MapLibre swaps the projection a moment later: the limits once more then -
		   the globe zoomed out further than the flat map goes comes back to the
		   whole world) */
		if (this.map && typeof this.map.once === 'function')
			this.map.once('idle', function() {
				self.applyLimits();
				/* (all of the world in view stays so: at the flat map's zoom the globe was
				   a small ball in the middle of a big empty map, until Fit was pressed) */
				if (self.globe ? whole : self.fitWorld)
					self.fitWorldView(self.globe);
			});
	},

	applyProjection: function() {
		this.globeButton.classList.toggle('lf-on', this.globe);
		this.app.classList.toggle('lf-globe', this.globe);
		/* Labels on the globe: placed afresh on every frame. MapLibre places them
		   only once the last change has faded in (LABEL_FADE), and a spinning
		   globe meanwhile showed names from its far side, and in the wrong
		   places, for a moment. On the flat map they fade in and out as usual.
		   (MapLibre has no setter for it: its own setting, where there is one.) */
		if (this.map && '_fadeDuration' in this.map)
			this.map._fadeDuration = this.globe ? 0 : LABEL_FADE;
		if (this.map && this.styleReady && typeof this.map.setProjection === 'function') {
			this.map.setProjection({ type: this.globe ? 'globe' : 'mercator' });
			if (this.globe)
				fixGlobeTiles(this.map);
		}
		this.applyFades();
		this.placeRim();
	},

	/* the satellite photo's edges fading into the sea past them: the flat map
	   only - the globe stretches the photo's top row over the pole, and a ring
	   of the fade's colour would show at 85 degrees north there. At its sides
	   only while sea shows there (not on an endless map, which goes on, and not
	   zoomed in, where the photo goes on to the map's edge: Fiji is there) */
	applyFades: function() {
		var map = this.map, sides, full;
		if (!map || !this.styleReady)
			return;
		if (map.getLayer('lf-polar-fade'))
			map.setLayoutProperty('lf-polar-fade', 'visibility', this.globe ? 'none' : 'visible');
		if (map.getLayer('lf-side-fade')) {
			sides = !this.globe && !this.endless && this.seaAtSides();
			full = Math.log(this.viewSize().W / 512) / Math.LN2;   /* (the zoom where the world fills the map from side to side) */
			if (sides && typeof map.setLayerZoomRange === 'function')
				map.setLayerZoomRange('lf-side-fade', 0, Math.max(0.01, Math.min(SATELLITE_HD_FROM, full)));
			map.setLayoutProperty('lf-side-fade', 'visibility', sides ? 'visible' : 'none');
		}
	},

	/* ------------------------------------------------- drawing */

	setDrawMode: function(mode) {
		var self = this;
		this.drawMode = this.zone ? (mode || null) : null;
		if (this.prompt && (this.prompt.lfCircle ? this.drawMode !== 'circle' : this.drawMode && this.prompt.lfAlign))
			this.hidePrompt();
		/* a circle: tap the map, or put it around a place (home: at once) */
		if (this.drawMode === 'circle') {
			this.showPrompt(_('Pick a spot on the map - or put the circle around a place.'), [
				[ _('Around a location…'), function() { self.setDrawMode(null); self.openCircleAt(); }, true ] ]
				.concat(this.home() ? [ [ _('Around home'), function() { if (self.placeCircle(self.home())) self.stage(); } ] ] : [],
					[ [ _('Cancel'), function() { self.setDrawMode(null); } ] ]));
			this.prompt.lfCircle = true;
		}
		this.draft = [];
		this.cursor = null;
		this.addButton.classList.toggle('lf-on', this.drawMode === 'circle');
		this.addButton.textContent = this.drawMode === 'circle' ? _('Click the map…') : _('Add circle');
		this.polyButton.classList.toggle('lf-on', this.drawMode === 'polygon');
		this.polyButton.textContent = this.drawMode === 'polygon' ? _('Cancel polygon') : _('Draw polygon');
		if (this.undoButton) {
			this.undoButton.style.display = this.drawMode === 'polygon' ? '' : 'none';
			this.undoButton.disabled = true;
		}
		if (this.map) {
			this.map.getCanvas().style.cursor = this.drawMode ? 'crosshair' : '';
			if (this.map.doubleClickZoom)
				this.map.doubleClickZoom[this.drawMode === 'polygon' ? 'disable' : 'enable']();
		}
		this.drawDraft();
		this.updateNotice();
	},

	addDraftPoint: function(ev) {
		var lng = ev.lngLat.lng, lat = Math.max(-85, Math.min(85, ev.lngLat.lat)), first, prev, a, b, tol;

		if (this.draft.length) {
			prev = this.draft[this.draft.length - 1];
			while (lng - prev[0] > 180) lng -= 360;
			while (lng - prev[0] < -180) lng += 360;

			/* clicking the first corner closes the shape; repeated clicks (double-click) are ignored */
			if (this.map.project && ev.point) {
				first = this.map.project([ this.draft[0][0], this.draft[0][1] ]);
				tol = this.coarse() ? 24 : 10;
				if (this.draft.length >= 3 && Math.abs(first.x - ev.point.x) < tol && Math.abs(first.y - ev.point.y) < tol)
					return this.finishPolygon();
				a = this.map.project([ prev[0], prev[1] ]);
				if (Math.abs(a.x - ev.point.x) < 4 && Math.abs(a.y - ev.point.y) < 4)
					return;
			}
		}
		else {
			lng = wrapLon(lng);
		}
		b = [ lng, lat ];
		this.draft.push(b);
		this.draftChanged();
	},

	/* take back the last corner placed while drawing */
	undoDraftPoint: function() {
		if (this.drawMode !== 'polygon' || !this.draft.length)
			return;
		this.draft.pop();
		if (!this.draft.length) this.cursor = null;
		this.draftChanged();
	},

	draftChanged: function() {
		this.polyButton.textContent = this.draft.length >= 3 ? _('Finish polygon') : _('Cancel polygon');
		if (this.undoButton)
			this.undoButton.disabled = !this.draft.length;
		this.drawDraft();
		this.updateNotice();
	},

	finishPolygon: function() {
		if (this.drawMode !== 'polygon' || this.draft.length < 3 || !this.zone)
			return this.setDrawMode(null);
		this.polygons[this.zone].push(normalizePolygon(this.draft));
		this.setDrawMode(null);
		this.selected = { kind: 'polygon', idx: this.polygons[this.zone].length - 1 };
		this.finishedAt = Date.now();   /* the click that finished it must not deselect it */
		this.regionsChanged();
	},

	/* edges that are not exactly horizontal / vertical yet */
	nearlyStraightEdges: function(pts) {
		var n = pts.length, c = 0;
		for (var i = 0; i < n; i++)
			if (!alignedKind(pts[i], pts[(i + 1) % n])) c++;
		return c;
	},

	/* The align offer belongs to the selected polygon: it stays on screen while the
	 * polygon is selected and has edges that are almost straight, and goes away
	 * when it is deselected, aligned, or the user chooses to keep it as drawn. */
	updateAlignPrompt: function() {
		var self = this, zone = this.zone, sel = this.selected, pts, n, sig;
		if (!sel || sel.kind !== 'polygon' || this.drawMode || !(pts = (this.polygons[zone] || [])[sel.idx])) {
			if (this.prompt && this.prompt.lfAlign) this.hidePrompt();
			return;
		}
		n = this.nearlyStraightEdges(pts);
		sig = zone + '|' + formatPolygon(pts);
		if (!n || this.keepDrawn === sig) {
			if (this.prompt && this.prompt.lfAlign) this.hidePrompt();
			return;
		}
		if (this.prompt && this.prompt.lfAlign === sig)
			return;   /* already showing for exactly this shape */
		this.showPrompt(_('Make every edge straight? Your shape becomes a square / rectangle.'), [
			[ _('Align'), function() { self.straightenSelected(); }, true ],
			[ _('Keep as drawn'), function() { self.keepDrawn = sig; } ]
		]);
		this.prompt.lfAlign = sig;
	},

	/* straighten polygon idx (default: the selected one); tells the user what happened */
	straightenSelected: function(idx) {
		var zone = this.zone, sel = this.selected, polys = this.polygons[zone] || [], cur, out, changed;
		if (idx == null) idx = sel && sel.kind === 'polygon' ? sel.idx : -1;
		cur = polys[idx];
		if (!cur)
			return false;
		out = normalizePolygon(straightenPolygon(cur));
		changed = out.length !== cur.length || out.some(function(p, i) { return Math.abs(p[0] - cur[i][0]) > 1e-9 || Math.abs(p[1] - cur[i][1]) > 1e-9; });
		if (!changed) {
			this.flashNotice(_('Already straight - every edge is level or upright.'));
			return false;
		}
		polys[idx] = out;
		this.regionsChanged();
		this.drawServers();
		this.flashNotice(_('Edges straightened.'));
		return true;
	},

	flashNotice: function(text) {
		var self = this;
		this.flash = text;
		this.updateNotice();
		window.clearTimeout(this.flashTimer);
		this.flashTimer = window.setTimeout(function() { self.flash = null; self.updateNotice(); }, 4000);
	},

	showPrompt: function(text, buttons) {
		var self = this;
		this.hidePrompt();
		this.prompt = E('div', { 'class': 'lf-prompt' }, [ E('span', {}, text) ].concat(buttons.map(function(b) {
			return E('button', {
				'class': 'lf-btn lf-sm' + (b[2] ? ' lf-primary' : ''),
				'click': function(ev) { ev.preventDefault(); self.hidePrompt(); b[1](); }
			}, b[0]);
		})));
		this.mapNode.parentNode.appendChild(this.prompt);
	},

	hidePrompt: function() {
		if (this.prompt) { this.prompt.remove(); this.prompt = null; }
	},

	drawDraft: function() {
		var feats = [], pts = this.draft;
		if (!this.map || !this.styleReady || !this.map.getSource('lf-draft'))
			return;
		if (pts.length) {
			var line = pts.slice();
			if (this.cursor) line.push(this.cursor);
			if (line.length >= 2)
				feats.push({ type: 'Feature', geometry: { type: 'LineString', coordinates: line }, properties: {} });
			/* the first corner grows once the shape can be closed there */
			pts.forEach(function(p, i) {
				feats.push({ type: 'Feature', geometry: { type: 'Point', coordinates: p }, properties: { first: i === 0 && pts.length >= 3 ? 1 : 0 } });
			});
		}
		this.map.getSource('lf-draft').setData({ type: 'FeatureCollection', features: feats });
	},

	/* -------------------------------------------------------- zones */

	refreshZoneSelect: function() {
		var zones = uci.sections('lobbyfence', 'zone'), sel = this.zoneSelect;
		sel.innerHTML = '';
		zones.forEach(function(z) {
			sel.appendChild(E('option', { 'value': z['.name'] }, zoneShown(z, z['.name'])));
		});
		sel.style.display = zones.length ? '' : 'none';
		this.addButton.disabled = !zones.length;
		this.polyButton.disabled = !zones.length;
		this.deleteButton.style.display = zones.length ? '' : 'none';
	},

	showZone: function(zone) {
		this.serversRev = null;
		this.serversOf = null;
		this.zone = zone || null;
		this.selected = null;
		this.hidePrompt();
		this.servers = [];
		this.setDrawMode(null);

		if (this.zone && !this.circles[this.zone])
			this.circles[this.zone] = [];
		if (this.zone && !this.polygons[this.zone])
			this.polygons[this.zone] = [];
		if (this.zone)
			this.zoneSelect.value = this.zone;

		var sec = this.zone ? (uci.get('lobbyfence', this.zone) || {}) : {};
		this.countries = L.toArray(sec.country).map(function(c) { return String(c).toUpperCase(); });
		this.rules = { allow: L.toArray(sec.allow_ip), block: L.toArray(sec.block_ip) };

		this.renderWelcome();
		this.updateNotice();
		this.drawRegions();
		this.drawServers();
		this.renderServers();
		this.renderStatus();
		return this.refresh();
	},

	/* fresh counters for the shown zone ("lobbyfence live"), status.json as fallback */
	zoneLive: function() {
		var z = this.zoneStatus(), l = this.live && this.live.zones && this.live.zones[this.zone];
		if (!z && !l) return null;
		return Object.assign({}, z || {}, l || {});
	},

	zoneStatus: function() {
		var zs = (this.status && this.status.zones) || [], zone = this.zone;
		return zs.filter(function(z) { return z.id === zone; })[0] || null;
	},

	/* "enforce" + strict flag, with the router's defaults */
	zoneMode: function() {
		var sec = this.zone ? (uci.get('lobbyfence', this.zone) || {}) : {};
		var mode = sec.mode === 'monitor' ? 'monitor' : 'enforce', strict = sec.strict == null ? true : sec.strict === '1';
		return mode === 'monitor' ? 'monitor' : (strict ? 'strict' : 'enforce');
	},

	setZoneMode: function(m) {
		if (!this.zone || !uci.get('lobbyfence', this.zone))
			return;
		uci.set('lobbyfence', this.zone, 'mode', m === 'monitor' ? 'monitor' : 'enforce');
		uci.set('lobbyfence', this.zone, 'strict', m === 'strict' ? '1' : '0');
		this.stage();
		this.updateNotice();
		this.renderStatus();
		this.renderServers();
	},

	/* status.json + learned servers of the shown zone (polled) */
	refresh: function() {
		var self = this, zone = this.zone, began = Date.now();
		this.lastRefresh = began;
		this.refreshing = began;
		return Promise.all([
			fs.read('/tmp/lobbyfence/status.json').then(JSON.parse).catch(function() { return null; }),
			L.resolveDefault(callServiceList('lobbyfence'), {})
		]).then(function(r) {
			/* the server list can be large: only download it when the router says
			 * it changed (its revision number), or when it is not known yet */
			var zs = r[0] && (r[0].zones || []).filter(function(x) { return x.id === zone; })[0];
			var rev = zs && zs.rev != null ? zone + ':' + zs.rev : null;
			var want = zone && (rev == null || rev !== self.serversRev);
			return Promise.all([
				r[0], r[1],
				want ? fs.read('/tmp/lobbyfence/' + zone + '.servers').then(function(t) { self.serversRev = rev; return t; }).catch(function() { return ''; }) : Promise.resolve(null),
				L.resolveDefault(fs.exec('/usr/sbin/lobbyfence', [ 'live' ]), null)
			]);
		}).then(function(r) {
			try { self.live = r[3] && r[3].code === 0 ? JSON.parse(r[3].stdout) : null; } catch (e) { self.live = null; }
			/* the router reports whole seconds every 5 s; count down locally in between */
			var lz = self.live && self.live.zones && self.live.zones[zone];
			self.openUntil = lz && lz.open_left > 0 ? Date.now() + lz.open_left * 1000 : 0;
			var inst = (r[1] && r[1].lobbyfence && r[1].lobbyfence.instances) || {}, z;
			self.status = r[0];
			if (self.checkUpdated())
				return;
			self.checkSettings();
			self.running = Object.keys(inst).some(function(k) { return inst[k].running; });
			self.statusKnown = true;
			z = self.zoneStatus();
			/* (not the lists from before a server was allowed or blocked meanwhile:
			   its dot went back to the old colour until the next refresh) */
			if (z && z.allow && z.block && zone === self.zone && !self.ruleLast && !(self.rulesAt >= began))
				self.rules = { allow: z.allow, block: z.block };
			if (zone && zone === self.zone && r[2] != null) {
				self.servers = parseServers(r[2]);
				self.serversOf = zone;
			}
			/* nothing the map or the list shows has changed (same server list, same
			 * live traffic, same rules and filters): skip the redraw - at least once a
			 * minute it still happens, for "last seen" texts and the time filters */
			var sig = [ self.serversRev, self.servers.length, JSON.stringify(lz ? [ lz.active, lz.rate, lz.active_window ] : null),
				JSON.stringify(self.rules || null), self.range, self.ccFilter || '', self.filter || '', Math.floor(self.routerNow() / 60) ].join('|');
			/* A fresh list always needs a draw. Remember its actual revision so
			 * the next unchanged poll doesn't redraw it a second time. */
			var same = r[2] == null && sig === self.drawnSig && zone === self.drawnZone, ok = true;
			/* each part on its own: one that fails (it shouldn't) must not keep the others
			   - the server list above all - from updating; it is tried again next time */
			function part(name, fn) {
				try { fn(); }
				catch (e) { ok = false; console.error('LobbyFence: ' + name + ':', e); }
			}
			if (!same)
				part('map', function() { self.drawServers(); });
			part('panel', function() { self.redrawPanel(); });
			if (!same)
				part('server list', function() { whenReleased(self.panelNode, 'server list', function() { self.renderServers(); }); });
			if (!same) {
				self.drawnSig = ok ? sig : null;
				self.drawnZone = zone;
			}
		}).finally(function() {
			self.refreshing = 0;
		});
	},

	/*
	 * LuCI's own settings code (uci.js), for LobbyFence's settings:
	 * - asked for a whole section, uci.get() writes the changes not saved yet into its picture
	 *   of what the router has. A setting switched on and off again was then to be "removed",
	 *   the router did not have it and said so, and from then on every save failed. A copy is
	 *   handed out instead;
	 * - after a save it forgets the settings and reads them again: until they are back, the ones
	 *   just saved stay (home and everything else looked as if it was gone);
	 * - removing something that is not there (any more) is done, not a failed save;
	 * - for a setting changed there and back, older LuCI versions (GL.iNet's firmware) send a
	 *   change with nothing in it, which the router refuses: it is not sent.
	 */
	steadyUci: function() {
		var self = this, st = uci.state, get = uci.get, unload = uci.unload, load = uci.load, del = uci.callDelete, put = uci.callSet, kept = null;
		uci.get = function(conf, sid, opt) {
			var all = conf === 'lobbyfence' && opt == null && st.values[conf], own = all && all[sid];
			if (!own)
				return get.apply(uci, arguments);
			all[sid] = Object.assign({}, own);
			try { return get.apply(uci, arguments); }
			finally { all[sid] = own; }
		};
		uci.unload = function() {
			kept = null;
			if (self.inFlight && st.values.lobbyfence) {
				kept = {};
				uci.sections('lobbyfence').forEach(function(s) { kept[s['.name']] = Object.assign({}, uci.get('lobbyfence', s['.name'])); });
			}
			unload.apply(uci, arguments);
		};
		uci.load = function() {
			var asked = load.apply(uci, arguments);   /* (first: LuCI only asks for what it does not have) */
			if (kept && !st.values.lobbyfence)
				st.values.lobbyfence = kept;   /* the answer takes their place */
			kept = null;
			return asked;
		};
		if (typeof put === 'function')
			uci.callSet = function(conf, sid, values) {
				return conf === 'lobbyfence' && values && !Object.keys(values).length ? Promise.resolve() : put.apply(uci, arguments);
			};
		if (typeof del === 'function')
			uci.callDelete = function(conf) {
				var done = del.apply(uci, arguments);
				return conf !== 'lobbyfence' ? done : done.catch(function(err) {
					if (!/ubus code 4\b/.test(String(err && err.message || err)))
						throw err;
				});
			};
	},

	/* the status part again, without the user having done anything: not while they press
	   something there, nor the boxes they are typing in - then it catches up when they leave
	   (the packet counts go on meanwhile: they are what one looks at after setting a box) */
	redrawPanel: function() {
		var self = this;
		whenReleased(this.panelNode, 'panel', function() {
			if (self.editingPanel()) {
				self.statusDeferred = true;
				if (self.countsNode)
					self.countsNode.textContent = self.countsText();
			} else
				self.renderStatus();
		});
	},

	editingPanel: function() {
		var ae = document.activeElement;
		return !!(ae && /^(INPUT|SELECT|TEXTAREA)$/.test(ae.tagName) &&
			((this.statusSec && this.statusSec.contains(ae)) || (this.lagSec && this.lagSec.contains(ae))));
	},

	renderWelcome: function() {
		var self = this;
		this.overlay.innerHTML = '';
		if (this.zone) {
			this.overlay.style.display = 'none';
			return;
		}
		this.overlay.style.display = 'flex';
		function list(cls, mark, items) {
			return E('ul', { 'class': 'lf-wlist ' + cls }, items.map(function(t) {
				return E('li', {}, [ E('span', { 'class': 'lf-wmark', 'aria-hidden': 'true' }, mark), E('span', {}, t) ]);
			}));
		}
		this.overlay.appendChild(E('div', { 'class': 'lf-card lf-welcome' }, [
			E('h3', {}, _('Welcome to LobbyFence')),
			E('p', {}, _('LobbyFence decides which game servers your console, PC or phone is allowed to connect to, based on where in the world they are.')),
			E('div', { 'class': 'lf-wcols' }, [
				E('div', {}, [
					E('h4', { 'class': 'lf-wcan' }, _('What it can do')),
					list('lf-wyes', '✓', [
						_('You draw an area on the map - a circle or any shape.'),
						_('Game servers outside your area are blocked, so you only join matches hosted inside it.'),
						_('Only the device you pick is filtered. Everything else on your network works as normal.'),
						_('Every server your game uses shows up on the map: green = allowed, red = blocked.'),
						_('Click any server to always allow it or always block it.'),
						_('Comes with ready-made settings for popular games, or set up your own.'),
						_('Works with a VPN on the router: it checks the game\'s traffic before it goes into the tunnel.')
					])
				]),
				E('div', {}, [
					E('h4', { 'class': 'lf-wcant' }, _('What it can\'t do')),
					list('lf-wno', '✗', [
						_('It can\'t lower your ping or make a slow internet connection faster.'),
						_('It picks servers, not players - people from far away can still join a server near you.'),
						_('If your area has few servers, finding a match can take longer or fail.'),
						_('It can\'t make the game\'s matchmaking choose you differently (skill, lobbies).'),
						_('Server locations come from a free database and are sometimes wrong - you can fix them by hand.'),
						_('It can\'t see your game through a VPN app on the game device itself, so it won\'t filter while that app tunnels the game.')
					])
				])
			]),
			E('p', { 'class': 'lf-wsteps' }, _('How to start: 1. Pick your game and device. 2. Draw your area on the map. 3. Press Save & Apply.')),
			E('button', {
				'class': 'lf-btn lf-primary',
				'click': function(ev) { ev.preventDefault(); self.openNewZone(); }
			}, _('Create your first zone')),
			E('div', { 'class': 'lf-credit' }, _('Created by Darkness'))
		]));
	},

	/* "LobbyFence 1.1.0 - up to date", or the newer version on GitHub (when this
	   browser could ask), or just a link to the latest release */
	fillVersion: function(el) {
		var v = this.status && this.status.version, latest = this.latestVersion, build = testBuild(this.status);
		if (!el)
			return el;
		this.askLatest();
		el.innerHTML = '';
		el.appendChild(document.createTextNode(v ? _('LobbyFence %s').format(v) : 'LobbyFence'));
		if (v && build) {
			el.appendChild(document.createTextNode(' '));
			el.appendChild(E('strong', { 'class': 'lf-build' }, build));
		}
		el.appendChild(document.createTextNode(' · '));
		if (v && latest && newerVersion(latest, v))
			el.appendChild(E('a', { 'class': 'lf-newer', 'href': RELEASES_URL, 'target': '_blank', 'rel': 'noopener noreferrer' },
				_('version %s is out - update').format(latest)));
		else if (v && latest)
			el.appendChild(document.createTextNode(_('up to date')));
		else
			el.appendChild(E('a', { 'href': RELEASES_URL, 'target': '_blank', 'rel': 'noopener noreferrer' }, _('latest version')));
		return el;
	},

	/* changes the router does not have yet: not saved, or saved and not applied */
	unapplied: function() {
		return !!(this.pendingApply || this.saving || uci.staged || Object.keys(this.dirty || {}).length);
	},

	openUpdate: function() {
		var self = this, closed = false, started = false;
		var platform = TOMATO ? 'freshtomato' : MERLIN ? 'asuswrt-merlin' : DDWRT ? 'ddwrt' : UNIFI ? 'unifi' : MIKROTIK ? 'mikrotik' : 'openwrt';
		var message = E('p', { 'class': 'lf-update-status', 'role': 'status' }, _('Asking the router…'));
		var offer = E('div', { 'class': 'lf-update-offer' });
		var close = E('button', { 'type': 'button', 'class': 'cbi-button lf-update-close', 'data-modal-cancel': '1', 'click': function() {
			closed = true;
			ui.hideModal();
		} }, _('Cancel'));
		var actions = E('div', { 'class': 'right' }, [ close ]);
		var failed = _('Could not verify a newer package. Check the connection, router clock and certificates, then check again.');
		var unknown = _('Update status unknown. Reopen LobbyFence and check the installed version before trying again.');
		var waiting = _('Updating LobbyFence… Keep the router powered on. The page may disconnect briefly.');
		var warning = _('Do not update if you suspect GitHub or the LobbyFence repository has been compromised.');
		var acknowledge = E('input', { 'type': 'checkbox', 'class': 'lf-update-ack' });
		var stamp = 0;
		function blocked() { return self.unapplied(); }
		function finish(text) {
			offer.innerHTML = '';
			message.textContent = text;
			actions.innerHTML = '';
			close.textContent = _('Close');
			actions.appendChild(close);
		}
		function run(args) {
			return fs.exec('/usr/sbin/lobbyfence', args).then(function(r) {
				if (!r || r.code !== 0) throw new Error();
				return (r.stdout || '').trim();
			});
		}
		function poll() {
			if (closed || !message.parentNode) return;
			if (Date.now() - stamp > 180000) return finish(unknown);
			window.setTimeout(function() {
				if (closed) return;
				run([ 'update', 'status' ]).then(function(s) {
					if (s === 'failed') return finish(failed);
					if (s === 'install-error') return finish(_('Installation failed. Check the router before trying again.'));
					if (s === 'install-space') return finish(_('There is not enough free storage on the router for the update. Nothing was changed.'));
					if (s === 'done ' + target) {
						store('latest', { v: target, t: Date.now() });
						/* (the page is still the old one: again from the router) */
						window.setTimeout(function() { if (!closed) self.reloadPage(); }, 2000);
						return finish(_('LobbyFence %s installed. Reload the page.').format(target));
					}
					poll();
				}, poll);
			}, 2500);
		}
		function install() {
			if (closed || started || !acknowledge.checked) return;
			if (blocked()) return finish(_('Save & Apply your changes before updating.'));
			started = true;
			stamp = Date.now();
			finish(waiting);
			run([ 'update', 'install', token ]).then(function(s) {
				if (s === 'working') poll();
				else finish(s === 'failed' ? failed : _('This offer is no longer available. Check again.'));
			}, function() { finish(unknown); });
		}
		var target, token;
		ui.showModal(_('Update LobbyFence'), [ message, offer, actions ]);
		if (blocked()) return finish(_('Save & Apply your changes before updating.'));
		run([ 'update', 'check' ]).then(function(s) {
			if (closed) return;
			if (s === 'current') return finish(_('LobbyFence is up to date.'));
			if (s === 'requirements') return finish(_('The router needs curl with HTTPS, sha256sum, gzip and tar. Use the manual installer if any are missing.') +
				(window.LF_PLATFORM ? '' : ' ' + _('On OpenWrt: install curl under System > Software, then check again.')));
			if (s === 'space') return finish(_('At least 20 MiB free in /tmp is needed to update.'));
			if (s === 'busy') return finish(_('An update or check is already in progress.'));
			var a = s.split(' '), version = /^\d+\.\d+\.\d+$/;
			if (a.length !== 7 || a[0] !== 'offer' || !version.test(a[1]) || !version.test(a[2]) ||
			    !self.status || self.status.version !== a[1] || !newerVersion(a[2], a[1]) ||
			    a[3] !== 'lobbyfence-' + platform + '.tar.gz' || !/^[a-f0-9]{64}$/.test(a[4]) ||
			    !/^[1-9]\d*$/.test(a[5]) || !/^[a-f0-9]{32}$/.test(a[6]))
				return finish(failed);
			target = a[2];
			token = a[6];
			var build = testBuild(self.status);
			message.textContent = 'LobbyFence ' + a[1] + (build ? ' ' + build : '') + ' → ' + target + ' · ' + platform;
			offer.appendChild(self.releaseNotes(a[1], target));
			offer.appendChild(E('p', { 'role': 'alert' }, E('strong', {}, warning)));
			offer.appendChild(E('p', {}, _('The installer runs as root. GitHub provides both the package and its checksum. Back up your settings first.')));
			offer.appendChild(E('p', { 'style': 'overflow-wrap:anywhere;font-size:0.9em' }, 'SHA-256 · ' + a[4]));
			offer.appendChild(E('p', {}, E('label', {}, [ acknowledge, ' ', _('I understand the risk.') ])));
			var button = E('button', { 'type': 'button', 'class': 'cbi-button cbi-button-action lf-update-install',
				'click': install }, _('Install LobbyFence %s').format(target));
			button.disabled = true;
			acknowledge.addEventListener('change', function() { button.disabled = !acknowledge.checked; });
			actions.appendChild(document.createTextNode(' '));
			actions.appendChild(button);
		}).catch(function() { finish(failed); });
	},

	/* What's new from the version installed to the one offered: every release between,
	   the newest first, asked from GitHub by this browser. Updating never waits for
	   it: without an answer there is the link to the release page */
	releaseNotes: function(from, to) {
		var text = E('div', { 'class': 'lf-notes-text', 'lang': 'en', 'tabindex': 0 }, _('Loading…'));
		var box = E('div', { 'class': 'lf-notes' }, [
			E('strong', { 'class': 'lf-notes-head' }, _('What\'s new')), text,
			E('a', { 'href': RELEASES_URL, 'target': '_blank', 'rel': 'noopener noreferrer' }, _('Read the release notes on GitHub'))
		]);
		function none() { text.style.display = 'none'; }
		if (typeof window.fetch !== 'function') {
			none();
			return box;
		}
		window.fetch('https://api.github.com/repos/Femto-Gurifisu/Lobbyfence/releases?per_page=10',
			{ credentials: 'omit', referrerPolicy: 'no-referrer', cache: 'no-store' }).then(function(r) {
			return r.ok ? r.json() : null;
		}).then(function(list) {
			var shown = 0;
			text.innerHTML = '';
			(Array.isArray(list) ? list : []).filter(function(r) {
				if (!r || typeof r.tag_name !== 'string') return false;
				r.v = r.tag_name.replace(/^v/i, '');
				return /^\d+\.\d+\.\d+$/.test(r.v) && !r.draft && !r.prerelease && newerVersion(r.v, from) && !newerVersion(r.v, to);
			}).sort(function(a, b) { return newerVersion(a.v, b.v) ? -1 : 1; }).forEach(function(r) {
				var nodes = notesNodes(notesSection(r.body));
				if (!nodes.length) return;
				text.appendChild(E('h4', {}, 'LobbyFence ' + r.v));
				nodes.forEach(function(n) { text.appendChild(n); });
				shown++;
			});
			if (!shown) none();
		}).catch(none);
		return box;
	},

	/* the newest LobbyFence on GitHub, asked by this browser (not the router) at most
	   twice a day - nothing is sent but the question itself */
	askLatest: function() {
		var self = this, c = store('latest'), now = Date.now();
		if (this.latestAsked)
			return;
		this.latestAsked = true;
		if (c && typeof c.v === 'string' && now >= +c.t && now - c.t < 12 * 3600 * 1000) {
			this.latestVersion = c.v;
			return;
		}
		if (typeof window.fetch !== 'function')
			return;
		window.fetch('https://api.github.com/repos/Femto-Gurifisu/Lobbyfence/releases/latest',
			{ credentials: 'omit', referrerPolicy: 'no-referrer', cache: 'no-store' }).then(function(r) {
			return r.ok ? r.json() : null;
		}).then(function(j) {
			var v = j && typeof j.tag_name === 'string' ? j.tag_name.replace(/^v/i, '') : '';
			if (!/^\d+(\.\d+){1,3}$/.test(v))
				return;
			self.latestVersion = v;
			store('latest', { v: v, t: Date.now() });
			self.redrawPanel();
		}).catch(function() {});
	},

	hasRegion: function() {
		return !!((this.circles[this.zone] || []).length || (this.polygons[this.zone] || []).length || this.countries.length);
	},

	/* while drawing, the line above the map never gets shorter: the map below
	   it must not jump between two taps (the corners would land off target) */
	holdNoticeHeight: function() {
		var h = this.notice.offsetHeight || 0;
		if (h > (this.noticeMin || 0)) this.noticeMin = h;
		this.notice.style.minHeight = this.noticeMin ? this.noticeMin + 'px' : '';
	},

	updateNotice: function() {
		var n = this.notice, sec, parts = [], mode;
		n.innerHTML = '';
		if (!this.drawMode && this.noticeMin) {
			this.noticeMin = 0;
			n.style.minHeight = '';
		}
		if (!this.zone)
			return;

		if (this.drawMode === 'circle') {
			n.appendChild(E('strong', {}, this.coarse() ? _('Tap the map where you want to allow servers. You can resize the circle afterwards.')
				: _('Click the map where you want to allow servers. You can resize the circle afterwards.')));
			this.holdNoticeHeight();
			return;
		}
		if (this.drawMode === 'polygon') {
			var k = this.draft.length, tap = this.coarse();
			var few = function(x) { return tap ? nfmt(_('Tap the map to place the corners of your region (%d so far). Two fingers move the map.'), x)
				: nfmt(_('Click the map to place the corners of your region (%d so far).'), x); };
			var enough = function(x) { return tap ? nfmt(_('%d corners - tap the first (big) corner or Finish polygon to close it. Undo corner takes the last one back.'), x)
				: nfmt(_('%d corners - click the first corner, double-click or press Enter to finish. Backspace takes the last corner back, Esc cancels.'), x); };
			/* room for the longer of the two texts from the start: the map must not move between taps */
			n.appendChild(E('strong', {}, few(99).length > enough(99).length ? few(99) : enough(99)));
			this.holdNoticeHeight();
			n.innerHTML = '';
			n.appendChild(E('strong', {}, (k < 3 ? few : enough)(k)));
			this.holdNoticeHeight();
			return;
		}

		sec = uci.get('lobbyfence', this.zone) || {};
		mode = this.zoneMode();
		if (uci.get('lobbyfence', 'globals', 'enabled') !== '1')
			parts.push(E('span', { 'class': 'lf-warn' }, EMBED ? _('LobbyFence is switched off (Settings tab).') : _('LobbyFence is switched off (Zones page).')));
		if (sec.enabled !== '1')
			parts.push(E('span', { 'class': 'lf-warn' }, _('This zone is disabled.')));
		parts.push(mode === 'strict' ? _('Strict: only servers located inside your region (or allowed by you) get through.')
			: mode === 'enforce' ? _('Enforce: servers located outside your region are blocked; servers not located yet get through.')
			: _('Monitor: nothing is blocked - red dots show what would be.'));
		if (mode !== 'monitor' && !this.hasRegion())
			parts.push(E('span', { 'class': 'lf-warn' }, _('No region drawn yet - every server is blocked except your whitelist. Draw a circle or polygon.')));
		if (this.countries.length)
			parts.push(_('Also allowed: %s.').format(this.countries.join(', ')));
		if (this.updatedTo)
			parts.push(E('strong', { 'class': 'lf-flash' }, _('LobbyFence %s installed. Reload the page.').format(this.updatedTo)));
		if (this.flash)
			parts.push(E('strong', { 'class': 'lf-flash' }, this.flash));
		if (this.saving)
			parts.push(E('strong', {}, _('Saving…')));
		else if (this.pendingApply)
			parts.push(E('strong', {}, _('Changes saved - press Save & Apply to activate them.')));

		parts.forEach(function(p, i) {
			if (i) n.appendChild(document.createTextNode(' '));
			n.appendChild(typeof p === 'string' ? document.createTextNode(p) : p);
		});
	},

	/* ------------------------------------------------------ servers */

	/* the router's clock (servers are stamped with it), the browser's as fallback */
	routerNow: function() {
		return (this.live && this.live.time) || (this.status && this.status.updated) || Date.now() / 1000;
	},

	/* servers with packets in the last 30 s, straight from the router (null if unknown) */
	/* { ip: seconds since your device last sent to it } for servers active right now */
	activeSet: function() {
		var z = this.live && this.live.zones && this.live.zones[this.zone], set = {};
		if (!z || !z.active || typeof z.active !== 'object')
			return null;
		if (Array.isArray(z.active))
			z.active.forEach(function(ip) { set[ip] = 0; });
		else
			Object.keys(z.active).forEach(function(ip) { set[ip] = +z.active[ip] || 0; });
		return set;
	},

	/* { ip: packets per second } from the router; -1 = not measured yet */
	rateSet: function() {
		var z = this.live && this.live.zones && this.live.zones[this.zone];
		return (z && z.rate && typeof z.rate === 'object') ? z.rate : null;
	},

	/* real game traffic: at least 1 packet/s (keep-alive pings to allowed servers are
	 * much rarer); before a rate exists, a packet in the last 3 s counts */
	isActive: function(ip, act, rates) {
		if (!(ip in act)) return false;
		if (!rates) return true;   /* older router: no rates, trust its window */
		if (!(ip in rates) || rates[ip] < 0) return act[ip] <= 3;
		return rates[ip] >= 1;
	},

	/* does the zone block it? The game gets no answer from it then, and only tries it now and
	 * then (Marvel Rivals: every ten seconds) - it stays under Active now in between */
	isBlocked: function(s) {
		var mode = this.zoneMode(), st = mode === 'monitor' ? 'in' : this.effective(s);
		return st === 'out' || (mode === 'strict' && st === 'unknown');
	},

	activeWindow: function() {
		var z = this.live && this.live.zones && this.live.zones[this.zone];
		return (z && +z.active_window) || 15;
	},

	inRange: function(s, act, rates) {
		var secs = 0, r = this.range || 'active';
		if (r === 'active') {
			if (act === undefined) act = this.activeSet();
			if (act)
				return (s.ip in act && this.isBlocked(s)) || this.isActive(s.ip, act, rates === undefined ? this.rateSet() : rates);
			/* router too old for live traffic: fall back to "seen in the last ~2 passes" */
			secs = Math.max(90, 3 * (+(uci.get('lobbyfence', 'globals', 'interval')) || 20));
		}
		else
			RANGES.forEach(function(x) { if (x[0] === r) secs = x[1]; });
		return !secs || (s.ts > 0 && s.ts >= this.routerNow() - secs);
	},

	visibleServers: function(act, rates, counts) {
		var self = this, cc = this.ccFilter;
		if (act === undefined && (this.range || 'active') === 'active') act = this.activeSet();
		if (rates === undefined) rates = this.rateSet();
		/* Count countries before applying the country filter. Share the same
		 * snapshot with the rows so we only build the active IP set once. */
		return this.servers.filter(function(s) {
			if (!self.inRange(s, act, rates)) return false;
			if (counts && s.cc) counts[s.cc] = (counts[s.cc] || 0) + 1;
			return !cc || s.cc === cc;
		});
	},

	/* country dropdown: the countries of the servers in the chosen time range */
	renderCountries: function(counts) {
		var sel = this.countrySelect, cur = this.ccFilter || '';
		if (!sel) return;
		if (cur && !counts[cur]) counts[cur] = 0;
		var key = JSON.stringify(counts);
		if (key === this.ccKey) return;
		this.ccKey = key;
		sel.innerHTML = '';
		sel.appendChild(E('option', { 'value': '' }, _('All countries')));
		Object.keys(counts).sort().forEach(function(cc) {
			sel.appendChild(E('option', { 'value': cc }, flag(cc) + ' ' + cc + ' (' + fmtNum(counts[cc]) + ')'));
		});
		sel.value = cur;
	},

	confirmForgetAll: function() {
		var self = this, zone = this.zone;
		if (!zone) return;
		ui.showModal(_('Clear learned servers'), [
			E('p', {}, nfmt(_('Forget all %d servers this zone has learned? They are learned again the next time the game uses them. In strict mode a forgotten server is blocked until it has been located again (usually within a minute).'), this.servers.length)),
			E('div', { 'class': 'right' }, [
				leaveButton(_('Cancel')), ' ',
				E('button', { 'class': 'cbi-button cbi-button-negative', 'click': function() {
					ui.hideModal();
					self.forget([]);
				} }, _('Clear'))
			])
		]);
	},

	forget: function(ips) {
		var self = this;
		return execList('/usr/sbin/lobbyfence', [ 'forget', this.zone ], ips).then(function(all) {
			var res = all[all.length - 1] || {};
			if (res.code !== 0)
				ui.addNotification(null, E('p', {}, (res.stderr || res.stdout || '').trim() || _('Could not forget the servers.')), 'error');
			if (self.popup) self.popup.remove();
			return self.refresh();
		});
	},

	/* geography only: in / out / unknown */
	/* while (re)drawing many servers: remember each location's answer for the
	 * current region (thousands of servers share a few hundred places) */
	beginClassify: function() {
		var sig = JSON.stringify([ this.zone, this.circles[this.zone] || [], (this.polygons || {})[this.zone] || [], this.countries ]);
		if (!this.clsCache || this.clsCache.sig !== sig)
			this.clsCache = { sig: sig, map: {} };
		this.clsOn = true;
	},
	endClassify: function() {
		this.clsOn = false;
	},

	classifyFast: function(s) {
		if (this.clsOn && this.clsCache && s.lat != null) {
			var key = s.lat + ',' + s.lon + ',' + s.cc, m = this.clsCache.map;
			return key in m ? m[key] : (m[key] = this.classify(s));
		}
		return this.classify(s);
	},

	classify: function(s) {
		var list = this.circles[this.zone] || [], polys = (this.polygons && this.polygons[this.zone]) || [], i;
		if (s.lat == null || s.lon == null)
			return 'unknown';
		if (!list.length && !polys.length && !this.countries.length)
			return 'out';   /* no region drawn yet: nothing is inside */
		if (this.countries.indexOf(String(s.cc).toUpperCase()) >= 0)
			return 'in';
		for (i = 0; i < list.length; i++)
			if (inCircle(list[i], s.lat, s.lon))
				return 'in';
		for (i = 0; i < polys.length; i++)
			if (inPolygon(polys[i], s.lat, s.lon))
				return 'in';
		return 'out';
	},

	/* your own rules win, exactly like on the router: allow first, then block */
	ruleFor: function(ip) {
		var r = this.rules || {};
		if (inList(r.allow, ip)) return 'allow';
		if (inList(r.block, ip)) return 'block';
		return '';
	},

	/* (a relay the zone always blocks: the router says which those are) */
	effective: function(s) {
		var rule = this.ruleFor(s.ip);
		if (!rule && s.state === 'relay')
			return 'out';
		return rule === 'allow' ? 'in' : rule === 'block' ? 'out' : (this.clsOn ? this.classifyFast(s) : this.classify(s));
	},

	/* Map geometry and the router configuration always use kilometres.
	   Switching display units never rewrites a saved radius. */
	distanceValue: function(km) {
		return Math.round(this.distanceUnit === 'mi' ? km / KM_PER_MILE : km);
	},

	homeDistanceText: function(km) {
		return (this.distanceUnit === 'mi' ? _('%s mi from home') : _('%s km from home')).format(fmtNum(this.distanceValue(km)));
	},

	/* km between a server and the nearest circle edge, at the circle's scale (null without circles) */
	kmOutside: function(s) {
		var list = this.circles[this.zone] || [], best = null;
		list.forEach(function(c) {
			var d = (circleReach(c, s.lat, s.lon) - 1) * c.r;
			if (best === null || d < best) best = d;
		});
		return best;
	},

	serverFeatures: function() {
		var self = this, groups = {}, act = (this.range || 'active') === 'active' ? this.activeSet() : null, win = this.activeWindow();
		this.beginClassify();
		this.visibleServers(act).forEach(function(s) {
			if (s.lat == null)
				return;
			var state = self.effective(s), manual = self.ruleFor(s.ip), spot = spotKey(s.lat, s.lon);
			var key = spot + ',' + state + ',' + manual;
			var g = (groups[key] = groups[key] || { lat: s.lat, lon: s.lon, cc: s.cc, state: state, manual: manual, spot: spot, ips: [], age: Infinity });
			g.ips.push(s.ip);
			if (act && s.ip in act) g.age = Math.min(g.age, act[s.ip]);
		});
		this.endClassify();
		/* where kinds meet at one place: each its own slot (allowed first), side by side */
		var bySpot = {};
		Object.keys(groups).sort(function(a, b) { return (groups[a].state === 'in' ? 0 : 1) - (groups[b].state === 'in' ? 0 : 1) || (a < b ? -1 : 1); })
			.forEach(function(k) { (bySpot[groups[k].spot] = bySpot[groups[k].spot] || []).push(k); });
		Object.keys(bySpot).forEach(function(sp) {
			bySpot[sp].forEach(function(k, i) { groups[k].slot = bySpot[sp].length > 1 ? Math.min(3, i + 1) : 0; });
		});
		return Object.keys(groups).map(function(k) {
			var g = groups[k];
			return {
				type: 'Feature',
				geometry: { type: 'Point', coordinates: [ g.lon, g.lat ] },
				/* dots fade as the server goes quiet (Active now) */
				properties: { state: g.state, manual: g.manual, cc: g.cc, count: g.ips.length, ips: g.ips.join(' '), spot: g.spot, slot: g.slot,
					fade: isFinite(g.age) ? Math.max(0.3, 0.95 - 0.65 * Math.min(1, g.age / win)) : 0.9 }
			};
		});
	},

	drawServers: function() {
		var source = this.map && this.styleReady && this.map.getSource('lf-servers');
		if (!source) return;
		var feats = this.serverFeatures();
		/* Rates and list ages can change without moving or recolouring a dot.
		 * Avoid re-tiling the usual small live layer. Leave large history views
		 * out of this cache and always populate a newly loaded style. */
		var key = feats.length <= 128 ? JSON.stringify(feats) : null;
		if (source !== this.lastServerSource || key === null || key !== this.lastServerKey) {
			source.setData({ type: 'FeatureCollection', features: feats });
			this.lastServerSource = source;
			this.lastServerKey = key;
		}
		this.pulseNew(feats);
	},

	/* a server that appears on the map (a new one learned, or one coming into use
	   under Active now) announces itself: its dot pulses three times in 3 s, a
	   ring rippling out of it in the dot's colour each time. Not for what is there when the map opens or the zone, time
	   range or country changes, nor for a crowd turning up at once (a dozen and
	   more: just the dots), nor for people who ask for less motion. */
	pulseNew: function(feats) {
		var self = this, ml = this.ml, t = this.theme().overlay, now = {}, fresh = [],
			ctx = [ this.zone, this.range || 'active', this.ccFilter || '' ].join('|'),
			still = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
		feats.forEach(function(f) {
			String(f.properties.ips).split(' ').forEach(function(ip) { now[ip] = f; });
		});
		if (this.pulseCtx === ctx && this.pulseSeen)
			Object.keys(now).forEach(function(ip) {
				if (!self.pulseSeen[ip] && fresh.indexOf(now[ip]) < 0) fresh.push(now[ip]);
			});
		this.pulseCtx = ctx;
		this.pulseSeen = now;
		if (!ml || !ml.Marker || still || !fresh.length || fresh.length > 12)
			return;
		fresh.forEach(function(f) {
			var col = f.properties.state === 'in' ? t.allowed : t.blocked, el = E('div', { 'class': 'lf-pulse', 'style': '--lf-pulse:' + col }, [ E('i'), E('i'), E('i') ]),
				m = new ml.Marker({ element: el }).setLngLat(f.geometry.coordinates).addTo(self.map);
			window.setTimeout(function() { m.remove(); }, 3200);   /* (the third ring is through at 3 s) */
		});
	},

	/* every server shown at a spot (spotKey) - the dots of one place lie on top of
	   each other when their state or your rules differ, so a click lists them all */
	serversAt: function(spot) {
		return this.visibleServers().filter(function(s) { return s.lat != null && spotKey(s.lat, s.lon) === spot; })
			.map(function(s) { return s.ip; });
	},

	/* the rule of yours that decides a server (allow first, like ruleFor) and its entry:
	   the server's own address, or a range it is in ("45.10.0.0/16") */
	ruleMatch: function(ip) {
		var r = this.rules || {}, m = null;
		[ 'allow', 'block' ].some(function(rule) {
			return (r[rule] || []).some(function(e) { return cidrMatch(e, ip) && (m = { rule: rule, entry: e }); });
		});
		return m;
	},

	/* popup for one map dot: the servers there - one alone with its allow / block; several
	   each with their own, and the same for all of them at once */
	popupNode: function(ips, cc) {
		var self = this, mode = this.zoneMode(), t = this.theme().overlay, at = this.popupAt, byIp = {};
		this.servers.forEach(function(s) { byIp[s.ip] = s; });
		var rows = ips.slice().sort(ipOrder).map(function(ip) {
			var s = byIp[ip] || { ip: ip, lat: at ? at[1] : null, lon: at ? at[0] : null, cc: cc || '' };
			var m = self.ruleMatch(ip);
			/* (a range of yours - "45.10.0.0/16" - is not this server's to remove: Manage lists…) */
			return { ip: ip, state: self.effective(s), m: m, range: !!(m && m.entry !== ip) };
		});
		var one = rows.length === 1, r0 = rows[0];
		var nIn = rows.filter(function(r) { return r.state === 'in'; }).length;
		var blockedWord = mode === 'monitor' ? _('would be blocked') : _('blocked');
		this.popupList = null;

		function act(action, label, list, opts) {
			opts = opts || {};
			var a = { 'class': 'lf-btn ' + (opts.xs ? 'lf-xs' : 'lf-sm') + (opts.primary ? ' lf-primary' : ''),
				'click': ui.createHandlerFn(self, 'setRule', action, list) };
			if (opts.title) a.title = opts.title;
			return E('button', a, label);
		}
		function badge(r) {
			if (!r.m) return '';
			return E('span', { 'class': 'lf-badge' }, (r.m.rule === 'allow' ? _('allowed by you') : _('blocked by you')) +
				(r.range ? ' (' + r.m.entry + ')' : ''));
		}
		var home = (function() {
			var hk = self.home() && at ? distanceKm(self.home().lat, self.home().lon, at[1], at[0]) : null;
			return hk !== null ? E('div', { 'class': 'lf-muted lf-sm' }, self.homeDistanceText(hk)) : '';
		})();
		var forget = E('button', {
			'class': 'lf-btn lf-sm', 'title': _('Remove from the learned servers (it is learned again when used)'),
			'click': ui.createHandlerFn(self, 'forget', ips)
		}, _('Forget'));

		if (one) {
			var rule = r0.m && r0.m.rule, actions;
			if (rule === 'allow' && r0.range)
				actions = [];
			else if (rule === 'allow')
				actions = [ act('block', _('Block instead'), ips), act('unlist', _('Remove rule'), ips) ];
			else if (rule === 'block')
				actions = [ act('allow', _('Allow instead'), ips) ].concat(r0.range ? [] : [ act('unlist', _('Remove rule'), ips) ]);
			else
				actions = [ act('allow', _('Always allow'), ips, { primary: r0.state !== 'in' }), act('block', _('Always block'), ips, { primary: r0.state === 'in' }) ];
			return E('div', {}, [
				E('strong', {}, '1 ' + (r0.state === 'in' ? _('allowed') : blockedWord)),
				cc ? ' · ' + flag(cc) + ' ' + cc : '',
				home,
				E('div', { 'class': 'lf-pop-ips lf-ip' }, E('div', {}, [ r0.ip, badge(r0) ])),
				rule ? E('div', { 'class': 'lf-pop-rule lf-sm' }, r0.range
					? (rule === 'allow' ? _('You always allow %s, which this server is in - change that under Manage lists….')
						: _('You always block %s, which this server is in - change that under Manage lists….')).format(r0.m.entry)
					: (rule === 'allow' ? _('You always allow this server, wherever it is.') : _('You always block this server, wherever it is.'))) : '',
				E('div', { 'class': 'lf-pop-actions' }, actions.concat([ forget ]))
			]);
		}

		var list = this.popupList = E('div', { 'class': 'lf-pop-list' }, rows.map(function(r) {
			var btns;
			if (!r.m)
				btns = [ act('allow', _('Allow'), [ r.ip ], { xs: true, title: _('Always allow %s').format(r.ip) }),
					act('block', _('Block'), [ r.ip ], { xs: true, title: _('Always block %s').format(r.ip) }) ];
			else if (r.m.rule === 'allow')
				btns = r.range ? [] : [ act('block', _('Block'), [ r.ip ], { xs: true, title: _('Always block %s').format(r.ip) }),
					act('unlist', _('Remove rule'), [ r.ip ], { xs: true }) ];
			else
				btns = [ act('allow', _('Allow'), [ r.ip ], { xs: true, title: _('Always allow %s').format(r.ip) }) ]
					.concat(r.range ? [] : [ act('unlist', _('Remove rule'), [ r.ip ], { xs: true }) ]);
			return E('div', { 'class': 'lf-pop-row', 'data-ip': r.ip }, [
				dot(r.state === 'in' ? t.allowed : t.blocked),
				E('div', { 'class': 'lf-pop-ip' }, [ E('span', { 'class': 'lf-ip' }, r.ip), badge(r) ]),
				E('div', { 'class': 'lf-pop-rowbtns' }, btns)
			]);
		}));
		var exact = rows.some(function(r) { return r.m && !r.range; });
		return E('div', {}, [
			E('strong', {}, nIn === rows.length || !nIn ? fmtNum(rows.length) + ' ' + (nIn ? _('allowed') : blockedWord)
				: nfmt(mode === 'monitor' ? _('%d servers: %d allowed, %d would be blocked') : _('%d servers: %d allowed, %d blocked'),
					rows.length, nIn, rows.length - nIn)),
			cc ? ' · ' + flag(cc) + ' ' + cc : '',
			home,
			E('div', { 'class': 'lf-pop-hint lf-sm' }, _('Each server on its own, or all of them below.')),
			list,
			E('div', { 'class': 'lf-pop-actions' }, [
				act('allow', nfmt(_('Allow all %d'), rows.length), ips),
				act('block', nfmt(_('Block all %d'), rows.length), ips)
			].concat(exact ? [ act('unlist', _('Remove rules'), ips) ] : []).concat([ forget ]))
		]);
	},

	openPopup: function(coords, ips, cc) {
		var self = this, pop;
		if (!this.map || !this.ml)
			return;
		if (this.popup)
			this.popup.remove();
		this.popupAt = coords;
		this.popupIps = ips;
		this.popupCc = cc;
		pop = this.popup = sharpCard(new this.ml.Popup({ className: 'lf-server-popup', closeButton: true, maxWidth: ips.length > 1 ? '340px' : '280px' }))
			.setLngLat(coords)
			.setDOMContent(this.popupNode(ips, cc))
			.addTo(this.map);
		pop.on('close', function() { if (self.popup === pop) self.popup = null; });
	},

	/* the popup again after a change - its list where it was scrolled to */
	refreshPopup: function() {
		if (!this.popup || !this.popupIps)
			return;
		var top = this.popupList ? this.popupList.scrollTop : 0;
		var cardTop = this.popupList && this.popupList.parentNode ? this.popupList.parentNode.scrollTop : 0;
		this.popup.setDOMContent(this.popupNode(this.popupIps, this.popupCc));
		if (this.popupList) {
			this.popupList.scrollTop = top;
			if (this.popupList.parentNode) this.popupList.parentNode.scrollTop = cardTop;
		}
	},

	/* allow / block / unlist via the router - takes effect immediately. One after the
	   other: each answer carries the lists as they are then, so a quick second click
	   must not have its answer overtaken by the first one's. The same change asked
	   for again while it is still on its way is made once: an Asus router takes a
	   few seconds to answer, and a second (and third) click on a button that seemed
	   to do nothing sent the same change again each time */
	setRule: function(action, ips) {
		var self = this, run = function() { return self.applyRule(action, ips); },
			key = this.zone + ' ' + action + ' ' + ips.join(' '), last = this.ruleLast, p;
		if (last && last.key === key)
			return last.p;
		p = this.ruleQueue = (this.ruleQueue || Promise.resolve()).then(run, run);
		last = this.ruleLast = { key: key, p: p };
		p.then(function() { if (self.ruleLast === last) self.ruleLast = null; });
		return p;
	},

	applyRule: function(action, ips) {
		var self = this, zone = this.zone;
		return execList('/usr/sbin/lobbyfence', [ action, zone ], ips).then(function(all) {
			var res = all[all.length - 1] || {}, out = null;
			try { out = JSON.parse((res.stdout || '').trim()); } catch (e) {}
			if (!out || !out.ok) {
				var msg = (res.stderr || res.stdout || '').trim();
				ui.addNotification(null, E('p', {}, /no such zone/.test(msg)
					? _('Press Save & Apply first - the router does not know this zone yet.')
					: _('Could not change the rule: %s').format(msg || _('no answer'))), 'error');
				return;
			}
			if (zone === self.zone) {
				self.rules = { allow: out.allow || [], block: out.block || [] };
				self.rulesAt = Date.now();
			}
			self.renderRegions();
			self.drawServers();
			self.renderServers();
			self.refreshPopup();
		}).catch(function(err) {
			ui.addNotification(null, E('p', {}, errText(err)), 'error');
		});
	},

	focusServer: function(s) {
		if (s.lat == null)
			return;
		this.flyTo([ s.lon, s.lat ], 4);
		this.openPopup([ s.lon, s.lat ], [ s.ip ], s.cc);
	},

	renderServers: function() {
		var self = this, t = this.theme().overlay, groups = { 'in': [], out: [], unknown: [] }, list, rows, q = this.filter;
		var mode = this.zoneMode(), now = this.routerNow(), scroll = this.listNode.scrollTop;
		var act = (this.range || 'active') === 'active' ? this.activeSet() : null, rt = this.rateSet();
		var counts = {}, visible = this.visibleServers(act, rt, counts);

		this.renderCountries(counts);
		if (this.forgetButton)
			this.forgetButton.disabled = !this.servers.length;
		this.beginClassify();
		visible.forEach(function(s) { groups[self.effective(s)].push(s); });
		this.endClassify();

		var tabs = [
			[ 'in', _('Allowed'), t.allowed ],
			[ 'out', mode === 'monitor' ? _('Would block') : _('Blocked'), t.blocked ],
			[ 'unknown', _('Unknown'), t.unknown ]
		];
		this.tabsNode.innerHTML = '';
		tabs.forEach(function(tab) {
			self.tabsNode.appendChild(E('button', {
				'class': 'lf-tab' + (self.tab === tab[0] ? ' lf-on' : ''),
				'data-list': tab[0],   /* (not "data-tab": LuCI puts a tab bar of its own above elements with that) */
				'click': function(ev) { ev.preventDefault(); self.tab = tab[0]; self.renderServers(); }
			}, [ dot(tab[2]), tab[1], E('span', { 'class': 'lf-muted' }, fmtNum(groups[tab[0]].length)) ]));
		});

		this.listNode.innerHTML = '';
		if (!this.zone) {
			this.listNode.appendChild(E('div', { 'class': 'lf-empty' }, _('Create a zone to start learning servers.')));
			return;
		}

		list = groups[this.tab].filter(function(s) {
			return !q || s.ip.toLowerCase().indexOf(q) >= 0 || s.cc.toLowerCase() === q;
		}).sort(function(a, b) { return b.ts - a.ts; });

		if (this.tab === 'out' && mode === 'monitor' && groups.out.length)
			this.listNode.appendChild(E('div', { 'class': 'lf-empty lf-sm' },
				_('Monitor mode: these servers are still reachable. They are blocked once the zone is set to Strict or Enforce.')));
		if (this.tab === 'unknown' && mode === 'strict' && groups.unknown.length)
			this.listNode.appendChild(E('div', { 'class': 'lf-empty lf-sm' },
				_('Strict mode blocks these until they are located (usually within a minute). Allow one by clicking it if you need it now.')));

		if (!list.length) {
			this.listNode.appendChild(E('div', { 'class': 'lf-empty' }, this.serversOf !== this.zone
				? _('Asking the router…')
				: q ? _('No server matches your search.')
				: this.servers.length && this.range !== 'all' && !visible.length
					? (this.range === 'active' ? _('No server is in use right now. Choose "Last hour" or "All learned" to see earlier ones.')
						: _('No server was used in this period. Choose "All learned" to see older ones.'))
				: (this.tab === 'in' ? _('No allowed servers learned yet. Play a match and they will appear here.')
				: this.tab === 'out' ? _('No servers outside your region so far.')
				: _('Every learned server has been located.'))));
			return;
		}

		rows = list.slice(0, MAX_ROWS).map(function(s) {
			var parts = [], km, rule = self.ruleFor(s.ip);
			if (rule)
				parts.push(rule === 'allow' ? _('allowed by you') : _('blocked by you'));
			if (s.lat == null)
				parts.push(s.state === 'relay' ? _('a relay, always blocked') : s.state === 'unloc' ? _('could not be located') : _('waiting for location'));
			else if (self.tab === 'out' && !rule && (km = self.kmOutside(s)) !== null && km > 0)
				parts.push((self.distanceUnit === 'mi' ? _('%s mi outside') : _('%s km outside')).format(fmtNum(self.distanceValue(km))));
			var hk = self.homeKm(s);
			if (hk !== null)
				parts.push(self.homeDistanceText(hk));
			if (act && s.ip in act)
				parts.push(rt && rt[s.ip] >= 1 ? _('%s packets/s').format(fmtNum(Math.round(rt[s.ip])))
					: act[s.ip] <= 1 ? _('traffic now') : nfmt(_('last traffic %d s ago'), act[s.ip]));
			else if (s.ts)
				parts.push(_('seen %s').format(ago(s.ts, now)));

			return E('div', {
				'class': 'lf-row',
				'title': s.lat == null ? _('Not located yet') : _('Show on map'),
				'click': function() {
					if (s.lat == null)
						self.openRuleDialog(s);
					else
						self.focusServer(s);
				}
			}, [
				dot(self.tab === 'in' ? t.allowed : self.tab === 'out' ? t.blocked : t.unknown),
				E('div', { 'class': 'lf-row-main' }, [
					E('div', { 'class': 'lf-ip' }, s.ip),
					parts.length ? E('div', { 'class': 'lf-muted lf-sm' }, parts.join(' · ')) : ''
				]),
				s.cc ? E('span', { 'class': 'lf-sm', 'title': s.cc }, flag(s.cc) + ' ' + s.cc) : ''
			]);
		});
		rows.forEach(function(r) { self.listNode.appendChild(r); });
		if (list.length > MAX_ROWS)
			this.listNode.appendChild(E('div', { 'class': 'lf-empty lf-sm' },
				nfmt(_('%d more - narrow it down with the search box.'), list.length - MAX_ROWS)));
		this.listNode.scrollTop = scroll;
	},

	/* servers without a location have no dot - allow / block them from the list */
	openRuleDialog: function(s) {
		var self = this, rule = this.ruleFor(s.ip);
		function btn(action, label) {
			return E('button', {
				'class': 'cbi-button', 'click': function() { ui.hideModal(); self.setRule(action, [ s.ip ]); }
			}, label);
		}
		ui.showModal(s.ip, [
			E('p', {}, s.state === 'relay' ? _('A relay: it answers from all over the world, so it says nothing about where the game\'s server is. This zone always blocks relays.')
				: s.state === 'unloc' ? _('The geolocation service could not locate this server.') : _('This server has not been located yet.')),
			E('div', { 'class': 'right' }, [
				leaveButton(_('Close')), ' ',
				rule ? btn('unlist', _('Remove rule')) : '', ' ',
				rule !== 'block' ? btn('block', _('Always block')) : '', ' ',
				rule !== 'allow' ? btn('allow', _('Always allow')) : ''
			])
		]);
	},

	/* ------------------------------------------------------- status */

	renderStatus: function() {
		var self = this, t = this.theme().overlay, st = this.status, z, sec = this.statusSec;
		var enabled = uci.get('lobbyfence', 'globals', 'enabled') === '1', geo = st && st.geo, api, res = this.apiResult;

		/* one status line: coloured dot + text that may wrap under itself */
		function line(colour, content, cls) {
			return E('div', { 'class': 'lf-status' + (cls ? ' ' + cls : '') }, [
				dot(colour), E('span', { 'class': 'lf-status-text' }, content)
			]);
		}
		function muted(text) {
			return E('span', { 'class': 'lf-muted' }, ' · ' + text);
		}

		sec.innerHTML = '';
		sec.appendChild(E('div', { 'class': 'lf-sechead' }, [
			E('h4', {}, _('Status')),
			this.fillVersion(E('div', { 'class': 'lf-version lf-panel-version' })),
			E('button', { 'class': 'lf-btn lf-update-check', 'type': 'button',
				'click': this.openUpdate.bind(this) }, _('Check for updates'))
		]));
		this.renderLag();

		/* (until the router's first answer: not "Not running" with a Start button for a
		   moment while it is running - the page opens before that answer is in) */
		if (!enabled)
			sec.appendChild(line(t.unknown, _('LobbyFence is off')));
		else if (!this.statusKnown)
			sec.appendChild(line(t.unknown, E('span', { 'class': 'lf-muted' }, _('Asking the router…'))));
		else if (this.running)
			sec.appendChild(line(t.allowed, [ _('Running'), st && st.active ? muted(_('rules loaded'))
				: E('span', { 'class': 'lf-warn' }, ' · ' + _('rules not loaded')) ]));
		else
			sec.appendChild(line(t.blocked, [ _('Not running'), ' ', E('button', {
				'class': 'lf-btn lf-sm lf-primary',
				'click': ui.createHandlerFn(this, 'startService')
			}, _('Start LobbyFence')) ]));

		/* the game (preset) the zone filters, and a way to switch it */
		if (this.zone && uci.get('lobbyfence', this.zone)) {
			var gp = this.zonePreset(), zsec = uci.get('lobbyfence', this.zone), ztypes = zoneTypes(zsec), zdevs = zoneDevices(zsec);
			var showTypes = needsPlatform(gp);
			sec.appendChild(E('div', { 'class': 'lf-line lf-zonegame', 'style': 'margin:6px 0 0' }, [
				E('span', { 'class': 'lf-muted lf-sm' }, _('Game') + ':'),
				E('span', { 'class': 'lf-sm', 'style': 'flex:1;min-width:0' }, gp ? (gp.custom ? _('Custom ports') : gp.label + (showTypes && ztypes.length ? ' · ' + ztypes.map(platformName).join(' + ') : '') + (self.portsNarrowed(gp) ? ' · ' + _('own ports') : '')) : _('Custom ports')),
				E('button', { 'class': 'lf-btn lf-sm lf-portsseen', 'title': _('The server ports this zone\'s devices used while playing - narrow the zone to its game\'s real ports'),
					'click': function(ev) { ev.preventDefault(); self.openPortsSeen(); } }, _('Ports…')),
				E('button', { 'class': 'lf-btn lf-sm lf-changegame', 'title': _('Switch this zone to another game preset (its ports and recommended settings); the devices and the region stay'),
					'click': function(ev) { ev.preventDefault(); self.openChangeGame(); } }, _('Change…'))
			]));
			/* the devices the zone filters (with their type: PC & console games) */
			sec.appendChild(E('div', { 'class': 'lf-line lf-zonedevs', 'style': 'margin:6px 0 0' }, [
				E('span', { 'class': 'lf-muted lf-sm' }, (zdevs.length === 1 ? _('Device') : _('Devices')) + ':'),
				/* (one a line, each with the ports it is filtered on when pointed at; a
				   click opens Devices…) */
				E('span', { 'class': 'lf-sm lf-zonedevs-list', 'style': 'flex:1;min-width:0;overflow-wrap:anywhere;cursor:pointer',
					'click': function() { self.openDevices(); } }, zdevs.length ? zdevs.map(function(d) {
					return E('div', { 'class': 'lf-zonedev', 'title': portsText(zoneTypePorts(zsec, gp, showTypes ? d.type : '')) },
						(self.deviceName(d.dev) || d.dev) + (showTypes && d.type ? ' (' + platformName(d.type) + ')' : ''));
				}) : _('none')),
				E('button', { 'class': 'lf-btn lf-sm lf-devsbtn', 'title': _('The devices this zone filters: add one, take one out, say whether each is a PC or a console'),
					'click': function(ev) { ev.preventDefault(); self.openDevices(); } }, _('Devices…'))
			]));
		}

		/* filtering mode of the shown zone */
		if (this.zone && uci.get('lobbyfence', this.zone)) {
			var cur = this.zoneMode();
			sec.appendChild(E('div', { 'class': 'lf-line lf-mode', 'style': 'margin:6px 0' }, [
				E('span', { 'class': 'lf-muted lf-sm' }, _('Filtering') + ':'),
				E('span', { 'class': 'lf-seg' }, [
					[ 'strict', _('Strict') ], [ 'enforce', _('Enforce') ], [ 'monitor', _('Monitor') ]
				].map(function(m) {
					return E('button', {
						'class': 'lf-btn lf-sm' + (cur === m[0] ? ' lf-on' : ''),
						'data-mode': m[0],
						'click': function(ev) { ev.preventDefault(); self.setZoneMode(m[0]); }
					}, m[1]);
				}))
			]));
		}

		if (this.zone && uci.get('lobbyfence', this.zone))
			this.renderBurst(sec, line);

		z = this.zoneLive();
		this.countsNode = null;
		if (z && z.enabled) {
			this.countsText = function() {
				var c = self.zoneLive() || z;
				return _('Game packets: %s').format(fmtNum(c.packets)) + ' · ' +
					(c.mode === 'enforce' ? _('Blocked: %s') : _('Would block: %s')).format(fmtNum(c.blocked));
			};
			this.countsNode = E('div', { 'class': 'lf-muted lf-sm lf-counts', 'style': 'margin:2px 0 6px 15px' }, this.countsText());
			sec.appendChild(this.countsNode);

			/* where the device is, and why nothing may show up yet */
			var devs = z.devices || [], v4 = devs.filter(function(a) { return a.indexOf(':') < 0; });
			var several = optList((uci.get('lobbyfence', this.zone) || {}).device).length > 1;
			if (z.macs && !devs.length)
				sec.appendChild(line(t.blocked, E('span', { 'class': 'lf-warn' }, several
					? _('Devices not seen on the network - are they connected? (looked up by MAC address)')
					: _('Device not seen on the network - is it connected? (looked up by MAC address)')), 'lf-sm'));
			else if (devs.length)
				sec.appendChild(line(t.allowed, (several ? _('Devices at %s') : _('Device at %s')).format(
					(v4.length ? v4.join(', ') : devs[0]) + (devs.length > v4.length && v4.length ? ' ' + nfmt(_('+ %d IPv6'), devs.length - v4.length) : '')), 'lf-sm'));
			/* the game goes on with a server that is blocked, on a port the zone doesn't filter
			   (Marvel Rivals: over TCP) - as the router saw it in the last hour */
			var gets = z.around;
			if (gets && gets.ports && this.zoneMode() !== 'monitor' && !this.unapplied() && this.routerNow() - gets.time < 3600)
				sec.appendChild(line(t.blocked, [ E('span', { 'class': 'lf-warn' },
					_('The game still reaches a blocked server on a port this zone doesn\'t filter: %s.').format(portNames(gets.ports.split(' ')))), ' ',
					E('a', { 'href': '#', 'class': 'lf-link', 'click': function(ev) { ev.preventDefault(); self.openPortsSeen(); } }, _('Block it too…')) ], 'lf-sm lf-around'));
			if (this.running && !z.packets && this.servers.length)
				sec.appendChild(line(t.unknown, E('span', { 'class': 'lf-muted' },
					_('No game traffic since the last start or change. It shows up here in your next match.')), 'lf-sm'));
			else if (this.running && !z.packets && this.serversOf === this.zone)
				sec.appendChild(line(t.unknown, E('span', { 'class': 'lf-warn' }, several
					? _('No game traffic from these devices yet. Play a match - if this stays at 0, the devices or the ports are wrong (the "Any game" preset catches everything).')
					: _('No game traffic from this device yet. Play a match - if this stays at 0, the device or the ports are wrong (the "Any game" preset catches everything).')), 'lf-sm'));
		}

		if (st && st.offload && DDWRT)
			sec.appendChild(line(t.blocked, E('span', { 'class': 'lf-warn' },
				_('The SFE fast path is on: a connection that is already running skips the filter after its first 128 packets. New servers are still checked. For full filtering set Setup → Basic Setup → Shortcut Forwarding Engine to CTF (or Disable).')), 'lf-sm'));
		else if (st && st.offload && UNIFI)
			sec.appendChild(line(t.blocked, E('span', { 'class': 'lf-warn' },
				_('The gateway\'s hardware acceleration is on: new servers are always checked, but once a match runs its packets can skip LobbyFence, so the packet counts and "active now" may stop moving.')), 'lf-sm'));
		else if (st && st.offload && (MERLIN || st.hnat))
			sec.appendChild(line(t.blocked, E('span', { 'class': 'lf-warn' },
				_('The router\'s hardware acceleration is on, and LobbyFence can\'t keep the game\'s connections out of it on this firmware: once a match runs, its packets skip LobbyFence, so the packet counts, "active now" and the lag simulator miss them. Servers are still learned and blocked. The Debug… report says why.')), 'lf-sm'));
		/* (Tomato64: FreshTomato has no such setting) */
		else if (st && st.offload && TOMATO)
			sec.appendChild(line(t.blocked, E('span', { 'class': 'lf-warn' },
				_('Flow offloading is on: a connection that is already running is not cut when its server gets blocked. Turn it off under Advanced → Firewall → Routing/NAT Offloading.')), 'lf-sm'));
		else if (st && st.offload)
			sec.appendChild(line(t.blocked, E('span', { 'class': 'lf-warn' }, st.conntrack
				? _('Flow offloading is on - blocked connections are cut, but turning it off (Network → Firewall) is more reliable.')
				: _('Flow offloading is on: a connection that is already running is not cut when its server gets blocked. Turn it off under Network → Firewall → Routing/NAT Offloading, or install the "conntrack" package.')), 'lf-sm'));

		/* geolocation API health, from the router's own bookkeeping */
		if (!this.statusKnown)
			api = null;
		else if (geo && geo.error)
			api = line(t.blocked, [ _('API problem: '), E('span', { 'class': 'lf-muted' }, routerText(geo.error)) ]);
		else if (geo && geo.last_ok)
			api = line(t.allowed, [ _('API OK'), muted(_('last lookup %s').format(ago(geo.last_ok, self.routerNow()))) ]);
		else
			api = line(t.unknown, _('API not used yet'));
		if (api && geo && geo.pending)
			api.lastChild.appendChild(muted(nfmt(_('%d waiting'), geo.pending)));
		if (api)
			sec.appendChild(api);

		/* problems the router recorded: the background service crashing, the last error
		   (their times are the router's, so they're measured by its clock, not this PC's) */
		var pr = st && st.problems, nowS = self.routerNow();
		if (pr && pr.crashes > 0 && nowS - pr.crash_time < 7 * 86400)
			sec.appendChild(line(t.blocked, [ E('span', { 'class': 'lf-warn' }, pr.crashes > 1
				? nfmt(_('The background service stopped unexpectedly %d times (last %s) and was started again.'), pr.crashes, ago(pr.crash_time, nowS))
				: _('The background service stopped unexpectedly (%s) and was started again.').format(ago(pr.crash_time, nowS))), ' ',
				E('a', { 'href': '#', 'class': 'lf-link', 'click': function(ev) { ev.preventDefault(); self.openDebug(); } }, _('Details…')) ], 'lf-sm lf-problem'));
		if (pr && pr.error && nowS - pr.error_time < 86400)
			sec.appendChild(line(t.blocked, [ _('Last error, %s: ').format(ago(pr.error_time, nowS)), E('span', { 'class': 'lf-muted' }, pr.error) ], 'lf-sm lf-problem'));
		/* the automatic reports are on unless switched off: said once in each browser */
		if (st && st.reports === 1 && !store('reportsSeen'))
			sec.appendChild(line(t.unknown, [
				_('LobbyFence sends its maintainer a report when it crashes or runs into an error, and once a week, with the personal data taken out on the router. See what is sent, or switch it off, under Debug….'), ' ',
				E('a', { 'href': '#', 'class': 'lf-link lf-reports-open', 'click': function(ev) {
					ev.preventDefault(); store('reportsSeen', true); self.renderStatus(); self.openDebug();
				} }, _('Settings…')), ' ',
				E('a', { 'href': '#', 'class': 'lf-link lf-reports-ok', 'click': function(ev) {
					ev.preventDefault(); store('reportsSeen', true); self.renderStatus();
				} }, _('OK'))
			], 'lf-sm lf-reports-note'));
		/* (FreshTomato) the router was reset to its defaults, so LobbyFence started
		   fresh too - its earlier settings are kept on the router for a while */
		if (pr && pr.fresh_time > 0 && nowS - pr.fresh_time < 7 * 86400)
			sec.appendChild(line(t.unknown, [
				(pr.fresh_why === 'reset'
					? _('The router was reset to its default settings, so LobbyFence started fresh too (%s). Your earlier zones and learned servers are kept.')
					: _('LobbyFence was started fresh %s. Your earlier zones and learned servers are kept.')).format(ago(pr.fresh_time, nowS)), ' ',
				E('a', { 'href': '#', 'class': 'lf-link lf-restore', 'click': function(ev) { ev.preventDefault(); self.restoreEarlier(); } }, _('Bring them back…'))
			], 'lf-sm lf-fresh'));

		if (res)
			sec.appendChild(res.ok
				? line(t.allowed, nfmt(_('Test passed: %s → %s %s in %d ms'), res.ip, flag(res.country), res.country, res.ms), 'lf-sm')
				: line(t.blocked, E('span', { 'class': 'lf-bad' }, _('Test failed: %s').format(routerText(res.error))), 'lf-sm'));

		sec.appendChild(E('div', { 'class': 'lf-line lf-tools', 'style': 'margin-top:8px' }, [
			E('button', {
				'class': 'lf-btn lf-sm',
				'title': _('Ask the geolocation service where 8.8.8.8 is, from the router'),
				'click': ui.createHandlerFn(this, 'testApi')
			}, _('Test API')),
			E('button', {
				'class': 'lf-btn lf-sm',
				'title': _('Collect and locate new servers now'),
				'click': ui.createHandlerFn(this, 'runCycle')
			}, _('Learn now')),
			E('button', {
				'class': 'lf-btn lf-sm lf-debugbtn',
				'title': _('Something not working? Download a report with the logs, crashes and settings, for finding the problem'),
				'click': function(ev) { ev.preventDefault(); self.openDebug(); }
			}, _('Debug…')),
			E('button', {
				'class': 'lf-btn lf-sm lf-serversbtn',
				'title': _('Download the servers LobbyFence has located, by game - or import a file from another router, so those servers are not looked up again'),
				'click': function(ev) { ev.preventDefault(); self.openServersFile(); }
			}, _('Servers file…'))
		].concat(this.zone && uci.get('lobbyfence', this.zone) ? [ E('button', {
			'class': 'lf-btn lf-sm lf-shareportsbtn',
			'title': _('Send this game\'s ports to LobbyFence, so everyone gets them in the next version'),
			'click': function(ev) { ev.preventDefault(); self.openPortsSeen(true); }
		}, [ shareIcon(), _('Share ports…') ]) ] : [])));
	},

	/* ------------------------------------------- lag simulator (netem) */

	renderLag: function() {
		var self = this, sec = this.lagSec, zone = this.zone, t = this.theme().overlay;
		var st = this.status, z = this.zoneStatus(), lag = (z && z.lag) || {};
		if (!sec) return;
		sec.innerHTML = '';
		if (!zone || !uci.get('lobbyfence', zone) || (st && st.lag_supported === false)) {
			/* no netem for this router's kernel: nothing to offer */
			sec.style.display = 'none';
			return;
		}
		sec.style.display = '';
		var on = uci.get('lobbyfence', zone, 'lag') === '1';
		var get = function(o, d) { var v = uci.get('lobbyfence', zone, o); return (v == null || v === '') ? d : v; };

		function save(opt, v) {
			uci.set('lobbyfence', zone, opt, String(v));
			self.stage();
			self.renderLag();
		}
		function num(opt, label, unit, max, step, hint) {
			var input = numBox({
				value: parseFloat(get(opt, '0')) || 0, min: 0, max: max, step: step, minD: 0, maxD: step < 1 ? 2 : 0,
				cls: 'lf-input lf-lag-' + opt, style: 'width:70px;padding:2px 5px;font-size:12px', title: hint,
				change: function(v) { save(opt, step < 1 ? +v.toFixed(2) : Math.round(v)); }
			});
			return E('label', { 'class': 'lf-lagrow', 'title': hint }, [ E('span', {}, label), E('span', { 'class': 'lf-lagin' }, [ input, ' ', unit ]) ]);
		}
		function list(cls, mark, items) {
			return E('ul', { 'class': 'lf-wlist ' + cls }, items.map(function(x) {
				return E('li', {}, [ E('span', { 'class': 'lf-wmark', 'aria-hidden': 'true' }, mark), E('span', {}, x) ]);
			}));
		}

		var toggle = E('label', { 'class': 'lf-switch', 'title': _('Switch the lag simulator on or off for this zone') }, [
			E('input', { 'type': 'checkbox', 'change': function() { save('lag', this.checked ? 1 : 0); } }),
			E('span', {}, on ? _('On') : _('Off'))
		]);
		toggle.firstChild.checked = on;

		var help = E('div', { 'class': 'lf-laghelp', 'style': this.lagHelp ? '' : 'display:none' }, [
			E('p', {}, _('Makes this device\'s game connection worse on purpose, so you can feel how a game plays on a bad connection - or test a setup before a match.')),
			E('h4', { 'class': 'lf-wcan' }, _('What it can do')),
			list('lf-wyes', '✓', [
				_('Add extra ping (e.g. +50 ms) - on the download, the upload, or both.'),
				_('Make the ping jump up and down (jitter).'),
				_('Lose some packets on purpose (packet loss), like a weak Wi-Fi.'),
				_('Only this zone\'s device and game are affected - everyone else is normal.'),
				_('Switch it off and everything is back to normal at once.')
			]),
			E('h4', { 'class': 'lf-wcant' }, _('What it can\'t do')),
			list('lf-wno', '✗', [
				_('It can\'t lower your ping or make anything faster - it only adds lag.'),
				_('It can\'t change other players\' ping or the game server.'),
				_('It doesn\'t pick different servers or lobbies - that is the region\'s job.'),
				TOMATO ? _('It doesn\'t work while the bandwidth limiter is on. With QoS on, all of the lag goes on the download.')
					: DDWRT ? _('The SFE fast path makes it miss packets.')
					: MERLIN ? _('It can\'t be used by more than 12 zones at the same time.')
					: UNIFI ? _('The gateway\'s hardware acceleration can make it miss packets once a match is running.')
					: _('It doesn\'t work while flow offloading is on, and needs a few router packages (see below).')
			])
		]);

		sec.appendChild(E('div', { 'class': 'lf-laghead' }, [
			E('h4', {}, _('Lag simulator')),
			E('button', { 'class': 'lf-btn lf-sm', 'title': _('What does this do?'), 'click': function(ev) {
				ev.preventDefault(); self.lagHelp = !self.lagHelp; help.style.display = self.lagHelp ? '' : 'none';
			} }, '?'),
			E('span', { 'class': 'lf-spacer' }),
			toggle
		]));
		sec.appendChild(help);
		if (!on) {
			sec.appendChild(E('div', { 'class': 'lf-muted lf-sm' }, _('Off - your connection is not changed. Press ? to see what it does.')));
			return;
		}
		var dir = get('lag_direction', 'both');
		var DIRS = [
			[ 'both', _('Both ways'), _('Split half and half between download and upload - the extra ping adds up to the number below.') ],
			[ 'down', _('Download only'), _('Server → you: what you see and hear from the game arrives late.') ],
			[ 'up', _('Upload only'), _('You → server: your moves and shots reach the server late.') ]
		];
		var dirSel = pageList(E('select', { 'class': 'lf-select lf-lag-lag_direction', 'style': 'font-size:12px;padding:2px 5px',
			'change': function() { save('lag_direction', this.value); } },
			DIRS.map(function(x) { return E('option', { 'value': x[0] }, x[1]); })));
		dirSel.value = dir;
		sec.appendChild(E('label', { 'class': 'lf-lagrow' }, [ E('span', {}, _('Direction')), dirSel ]));
		sec.appendChild(E('div', { 'class': 'lf-muted', 'style': 'font-size:11.5px;margin:-1px 0 4px' },
			(DIRS.filter(function(x) { return x[0] === dir; })[0] || DIRS[0])[2]));
		sec.appendChild(num('lag_delay', _('Extra ping'), 'ms', 5000, 1, _('Added to your ping (0-5000 ms)')));
		sec.appendChild(num('lag_jitter', _('Jitter (ping jumps by up to)'), 'ms', 2000, 1, _('How much the extra ping varies, up and down')));
		sec.appendChild(num('lag_loss', _('Packet loss'), '%', 100, 0.1, _('Share of packets that are thrown away (0-100 %)')));

		/* what the router reports */
		var tc = st ? st.tc : null, pkg = st && st.pkg === 'apk' ? 'apk update && apk add' : 'opkg update && opkg install';
		/* (the router's own tc - tc-tiny on OpenWrt 25 - does the job: tc-full only when there is none,
		   or when it refused a filter) */
		var need = pkg + (tc === true && lag.error !== 'nofilter' ? '' : ' tc-full') + ' kmod-netem kmod-ifb kmod-sched-core' + (dir !== 'down' ? ' kmod-sched-ctinfo' : '');
		function lineMsg(colour, content) {
			return E('div', { 'class': 'lf-status lf-sm' }, [ dot(colour), E('span', { 'class': 'lf-status-text' }, content) ]);
		}
		var nothing = !(+get('lag_delay', 0)) && !(+get('lag_jitter', 0)) && !(+get('lag_loss', 0));
		if (nothing)
			sec.appendChild(lineMsg(t.unknown, _('Set some extra ping, jitter or loss - with all at 0 nothing changes.')));
		else if (this.pendingApply || this.saving || !lag.on)
			sec.appendChild(lineMsg(t.unknown, _('Press Save & Apply to start it.')));
		else if (lag.active) {
			/* ASUS, DD-WRT: lf-lagd although the router has netem - say why (QoS, a netem that crashed), not just in a tooltip */
			var KIND = (MERLIN || DDWRT || UNIFI) && st && st.lag_kind;
			var ddWhy = DDWRT ? {
				tccrash: _('netem crashed on this DD-WRT build, so LobbyFence doesn\'t use it there - its own helper (lf-lagd) adds the lag instead.'),
				netemcrash: _('The router restarted while netem was in use, so LobbyFence doesn\'t use netem any more - its own helper (lf-lagd) adds the lag instead. If the restart had another cause (a power cut, say), delete %s over SSH and press Save & Apply.').format('/jffs/lobbyfence/.netem-loading')
			} : {};
			if (UNIFI)
				ddWhy = { nonetem: _('UniFi OS has no netem, so LobbyFence\'s own helper (lf-lagd) adds the lag.') };
			var lagdWhy = KIND && st.lag_kind !== 'netem' && st.lag_why ? (ddWhy[st.lag_why] || {
				busy: _('QoS (or the bandwidth limiter) is using the router\'s connection, so netem can\'t add the lag. LobbyFence\'s own helper (lf-lagd) adds it instead - QoS doesn\'t get in its way.')
			}[st.lag_why] || (DDWRT ? _('netem doesn\'t work on this DD-WRT build, so LobbyFence\'s own helper (lf-lagd) adds the lag instead. The Debug… report says why.')
				: _('netem couldn\'t be used on this router (%s), so LobbyFence\'s own helper (lf-lagd) adds the lag instead. The Debug… report says why.').format(st.lag_why))) : '';
			sec.appendChild(lineMsg('#f59e0b', [ E('strong', {}, nfmt(_('Active (%s): +%d ms ping, ±%d ms jitter, %s loss'),
				{ both: _('both ways'), down: _('download only'), up: _('upload only') }[lag.side || lag.dir || 'both'] || lag.dir,
				lag.delay, lag.jitter, fmtPct(lag.loss))),
				KIND ? E('span', { 'class': 'lf-muted', 'title': st.lag_kind === 'netem'
					? _('The kernel\'s own network emulator (netem) adds the lag.')
					: lagdWhy || _('LobbyFence\'s helper (lf-lagd) adds the lag - this router has no netem LobbyFence can use.') },
					' · ' + (st.lag_kind === 'netem' ? 'netem' : 'lf-lagd')) : '' ]));
			if (lagdWhy)
				sec.appendChild(E('div', { 'class': 'lf-muted lf-lag-why', 'style': 'font-size:11.5px;margin:2px 0 4px' }, [ lagdWhy ]));
			/* "both ways" is on one side alone: the other one's place for a queue is taken */
			if (lag.side)
				sec.appendChild(E('div', { 'class': 'lf-muted lf-lag-side', 'style': 'font-size:11.5px;margin:2px 0 4px' }, [ lag.side === 'down'
					? _('QoS is using the upload, so all of the lag is on the download. Your ping goes up by the same amount.')
					: _('QoS or the bandwidth limiter is using the download, so all of the lag is on the upload. Your ping goes up by the same amount.') ]));
			/* a coarse queue timer (DD-WRT's R7000 kernel: 10 ms steps) - the extra ping matches only on average */
			if (st && st.lag_kind !== 'nfqueue' && +st.lag_step > 1 && lag.delay > 0)
				sec.appendChild(E('div', { 'class': 'lf-muted lf-lag-step', 'style': 'font-size:11.5px;margin:2px 0 4px' },
					[ nfmt(_('This router times the lag in steps of %d ms, so at any moment the extra ping can be up to %d ms off - on average it matches the setting.'), +st.lag_step, Math.ceil(+st.lag_step / 2)) ]));
		}
		else if (EMBED && lag.error) {
			/* DD-WRT brings netem itself (built into its kernel, or a module of its own): what this build lacks */
			var ddT = DDWRT ? {
				nonetem: _('This DD-WRT build has no netem in its kernel, which the lag simulator needs - other DD-WRT builds have it. Nothing was changed.'),
				tcnonetem: _('This DD-WRT build\'s tc program can\'t set up netem, which the lag simulator needs. Nothing was changed.'),
				tcfail: _('This DD-WRT build\'s tc program failed to set up netem, which the lag simulator needs. Nothing was changed.'),
				tccrash: _('netem crashed on this DD-WRT build, so LobbyFence doesn\'t try it there again. Nothing was changed.'),
				netemrefused: _('The kernel refused this DD-WRT build\'s own netem module. Nothing was changed.')
			} : {};
			/* where the router's own pages switch off what has the lag's place (those menus are in English). Tomato: QoS has
			   the upload, the bandwidth limiter the download - and the upload too, without QoS. lag.side: the free one */
			var qosAt = TOMATO ? (lag.side === 'down' ? 'QoS → Basic Settings' : 'Misc → Bandwidth Limiter')
				: DDWRT ? 'NAT / QoS → QoS' : MERLIN ? 'Adaptive QoS → QoS' : 'QoS';
			var whyT = ddT[lag.error] || { nonetem: _('LobbyFence has no netem module for this firmware\'s kernel (%s).').format(st && st.kernel || '?'),
				tcnonetem: _('The router\'s tc program can\'t set up netem, which the lag simulator needs.'),
				tcfail: _('The router\'s tc program failed to set up netem, which the lag simulator needs. Nothing was changed.'),
				netemrefused: _('The router\'s kernel refused LobbyFence\'s netem module - it was built for a different firmware build. Nothing was changed.'),
				netemconfig: _('This firmware\'s kernel is configured differently from the one LobbyFence\'s netem module was built for, so the module is not used. Nothing was changed.'),
				netemcrash: _('The router restarted while the lag simulator was using netem (perhaps the netem module crashed it), so netem is not used again. If the restart had another cause (a power cut, say), delete %s over SSH and press Save & Apply.').format(MERLIN ? '/jffs/addons/lobbyfence/.netem-loading' : '/jffs/lobbyfence/.netem-loading'),
				selftest: _('The netem module failed its self-test on this router, so it is not used.'),
				noclassify: _('This firmware\'s firewall can\'t pick the lag queue (CLASSIFY is missing).'),
				busy: (!lag.side
					? _('The bandwidth limiter or QoS is using both sides of the connection, so there is no room for the lag. Turn it off (%s), then press Save & Apply.')
					: _('QoS or the bandwidth limiter is using this side of the connection. Choose "Both ways" above - all of the lag then goes on the other side - or turn it off (%s), then press Save & Apply.')).format(qosAt),
				notc: _('The router\'s traffic control (tc) refused the setup.'), nofilter: _('The router\'s traffic control refused the setup.'),
				nowan: _('No internet connection found for the upload side.'),
				toomany: _('At most 12 zones can use the lag simulator at the same time - switch it off in another zone.'),
				noqueue: _('This firmware\'s kernel has no packet queue (NFQUEUE), which the lag simulator needs on this router.'),
				lagdfail: _('The lag simulator\'s helper (lf-lagd) keeps stopping - see the System Log (lines with "lobbyfence"), then press Save & Apply.') }[lag.error] || _('The lag simulator could not start (%s).').format(lag.error);
			/* (and what the system itself said: tc's or the kernel's words) */
			sec.appendChild(lineMsg(t.blocked, [ E('span', { 'class': 'lf-warn' }, whyT),
				lag.detail ? E('span', { 'class': 'lf-muted lf-lag-detail' }, [ ' (', E('code', {}, String(lag.detail)), ')' ]) : '' ]));
		}
		else if (tc === false || lag.error) {
			var why = { notc: _('The "tc" program is missing.'), noifb: _('The ifb kernel module is missing.'),
				nonetem: _('The netem kernel module is missing.'), noclsact: _('The router\'s traffic control is missing.'),
				noctinfo: _('Upload lag needs the ctinfo kernel module, which is missing.'),
				nofilter: _('The router\'s traffic control is missing a part.') }[lag.error] || _('Router packages are missing.');
			sec.appendChild(lineMsg(t.blocked, [ E('span', { 'class': 'lf-warn' }, why + ' ' + _('Install them once over SSH - the lag simulator then starts by itself within a minute:')),
				E('code', { 'class': 'lf-cmd' }, need) ]));
		}
		if (st && st.offload)
			sec.appendChild(lineMsg(t.blocked, E('span', { 'class': 'lf-warn' }, UNIFI
				? _('The gateway\'s hardware acceleration is on, so once a match runs some game packets can skip the lag. Tell us how it goes (Debug… report).')
				: DDWRT
				? _('The SFE fast path is on, so most game packets skip the lag. Set Setup → Basic Setup → Shortcut Forwarding Engine to CTF (or Disable).')
				: MERLIN || st.hnat ? _('The router\'s hardware acceleration is on, and LobbyFence can\'t keep the game\'s connections out of it on this firmware, so most game packets skip the lag. The Debug… report says why.')
				: TOMATO ? _('Flow offloading is on, so most game packets skip the lag. Turn it off under Advanced → Firewall → Routing/NAT Offloading.')
				: _('Flow offloading is on, so most game packets skip the lag. Turn it off under Network → Firewall → Routing/NAT Offloading.'))));
	},

	/* the game preset a zone was made from (stored, or recognised from its ports) */
	zoneGame: function(zone) {
		var z = zone || this.zone, id = uci.get('lobbyfence', z, 'game'), p = presetById(id);
		if (p && p.burst != null)
			return p;
		if (p)
			return null;
		var label = String(uci.get('lobbyfence', z, 'label') || '').toLowerCase();
		if (/apex/.test(label)) return presetById('apex');
		if (/call of duty|\bcod\b|warzone/.test(label)) return presetById(/mobile/.test(label) ? 'codm' : 'cod');
		return null;
	},

	/* "Open for server tests" settings and live state */
	renderBurst: function(sec, line) {
		var self = this, zone = this.zone, z = this.zoneLive() || {};
		var bs = uci.get('lobbyfence', zone, 'burst_servers');
		var n = (bs == null || bs === '') ? 0 : +bs, open = +(uci.get('lobbyfence', zone, 'burst_open') || 20);

		function num(opt, value, min, max, title) {
			return E('input', {
				'type': 'number', 'class': 'lf-input lf-burst-' + opt, 'min': min, 'max': max, 'step': 1, 'value': value,
				'title': title, 'style': 'width:62px;padding:2px 5px;font-size:12px',
				'change': function() {
					var v = parseInt(this.value, 10);
					if (!isFinite(v) || v < min || v > max) { this.value = value; return; }
					uci.set('lobbyfence', zone, opt, String(v));
					self.stage();
					self.renderStatus();
				}
			});
		}

		sec.appendChild(E('div', { 'class': 'lf-line lf-sm lf-burst', 'style': 'margin:4px 0',
			'title': _('When this zone sees more than this many servers at once (a game testing data centres while you log in), all servers are let through for a short while. Your region applies again as soon as it is over.') + ' ' + _('0 = off (the default, and recommended). Keep it at 0 for games with strict server checks such as Apex Legends. Whether a game needs it varies: only raise it if logging in or matchmaking fails while filtering. Games such as Call of Duty do not need it.') }, [
			E('span', { 'class': 'lf-muted', 'style': 'flex-basis:100%' }, _('Open for server tests') + (n > 0 ? '' : ' (' + _('off') + ')') + ':'),
			E('span', { 'style': 'white-space:nowrap;display:inline-flex;gap:4px;align-items:center' }, [
				_('more than'), num('burst_servers', n, 0, 10000, _('Servers at once (0 = off)')), _('servers')
			]),
			E('span', { 'style': 'white-space:nowrap;display:inline-flex;gap:4px;align-items:center' }, [
				'→ ' + _('open for'), num('burst_open', open, 1, 3600, _('Seconds the zone stays open after the last burst')), _('s')
			]),
			E('span', { 'class': 'lf-muted', 'style': 'flex-basis:100%;font-size:11.5px;line-height:1.35' },
				burstAdvice(this.zoneGame()))
		]));

		var left = this.openLeft();
		if (n > 0 && left > 0)
			sec.appendChild(line('#f59e0b', E('strong', {}, fillIn(_('Open for server tests - all servers allowed (%s s left)'),
				E('span', { 'class': 'lf-open-left' }, fmtNum(left)))), 'lf-sm'));
		else if (n > 0 && z.opened > 0)
			sec.appendChild(E('div', { 'class': 'lf-muted lf-sm', 'style': 'margin:0 0 4px 15px' },
				_('%s packets let through during server tests').format(fmtNum(z.opened))));
	},

	/* the zones, settings and learned servers from before LobbyFence started
	   fresh (FreshTomato: after a reset to factory defaults) - back in place */
	restoreEarlier: function() {
		var self = this, msg = E('p', { 'style': 'min-height:1.2em' });
		var go = E('button', { 'class': 'cbi-button cbi-button-positive important', 'click': function() {
			go.disabled = true;
			msg.textContent = _('Bringing them back…');
			fs.exec('/usr/sbin/lobbyfence', [ 'restore' ]).then(function(res) {
				if (!res || res.code !== 0)
					throw new Error((res && (res.stderr || res.stdout) || '').trim() || _('unknown error'));
				msg.textContent = _('Done - loading them…');
				window.setTimeout(function() { self.reloadPage(); }, 600);
			}).catch(function(err) {
				msg.textContent = _('Could not bring them back: %s').format(errText(err));
				go.disabled = false;
			});
		} }, _('Bring them back'));
		ui.showModal(_('Bring back the earlier settings'), [
			E('p', {}, _('LobbyFence keeps the zones, settings and learned servers it had before it started fresh. Bring them back in place of the ones it uses now? (The ones it uses now are kept on the router as well.)')),
			msg,
			E('div', { 'class': 'right' }, [
				leaveButton(_('Cancel')), ' ', go
			])
		]);
	},

	/* LobbyFence was updated while this page is open (with its button, or over SSH): the panel
	   shows the new version, but the page is still the old one. It loads itself again - once
	   nothing is being done in it; until then it says so. true: it is loading again */
	checkUpdated: function() {
		var st = this.status, now = st && st.version ? (st.version + ' ' + (testBuild(st) || '')).trim() : '';
		if (!now)
			return false;
		if (!this.openedWith)
			this.openedWith = now;
		if (now === this.openedWith) {
			this.updatedTo = null;
			return false;
		}
		this.updatedTo = now;
		if (this.inHand()) {
			this.updateNotice();
			return false;
		}
		this.reloadPage();
		return true;
	},

	/* something here that loading the page again would throw away */
	inHand: function() {
		return !!(this.saving || Object.keys(this.dirty || {}).length || this.drawMode || this.editingPanel() ||
			document.body.classList.contains('modal-overlay-active'));
	},

	/* The settings were changed somewhere else - a second window, the phone, the router's command
	   line: this page would go on showing the old ones (a zone that filters as "Monitor"). The
	   router counts the changes (status: "conf"); when the number is another one, its settings are
	   compared with the ones shown here - after this page's own Save & Apply they are the same -
	   and only different ones load the page again. */
	checkSettings: function() {
		var self = this, no = this.status && this.status.conf;
		if (no == null || typeof uci.callLoad !== 'function')
			return;
		if (this.confSeen == null)
			this.confSeen = no;
		function wait() { return self.inHand() || self.full || document.fullscreenElement || document.webkitFullscreenElement; }
		if (no === this.confSeen || this.confAsked || wait())
			return;
		this.confAsked = true;
		L.resolveDefault(uci.callLoad('lobbyfence'), null).then(function(r) {
			var now = r ? Object.keys(r).map(function(k) { return r[k]; }) : [];
			self.confAsked = false;
			if (!now.length || wait())      /* (no answer, or something was begun meanwhile: with the next refresh) */
				return;
			if (settingsText(now) === settingsText(uci.sections('lobbyfence')))
				self.confSeen = no;
			else
				whenReleased(self.app, 'settings', function() { if (!wait()) self.reloadPage(); });
		});
	},

	/* the page again from the router (other settings than the ones loaded) */
	reloadPage: function() {
		window.location.reload();
	},

	openLeft: function() {
		return this.openUntil ? Math.max(0, Math.ceil((this.openUntil - Date.now()) / 1000)) : 0;
	},

	/* once a second: smooth countdown, and redraw the panel when the zone closes */
	tick: function() {
		var el = this.statusSec && this.statusSec.querySelector('.lf-open-left'), left = this.openLeft(), now = Date.now();
		if (el && left > 0)
			el.textContent = fmtNum(left);
		else if (el || (this.openUntil && left === 0)) {
			this.openUntil = 0;
			this.redrawPanel();
		}
		if (this.tallWaits)      /* (the page's height changed while a window was open) */
			this.fitTall();
		/* the page normally refreshes every 5 s through LuCI's own loop - which stops when
		   LuCI's "Refreshing / Paused" switch at the top is paused, and waits while an answer
		   is late. Keep the map and the server list live anyway: every 15 s at most (30 s
		   while LobbyFence is off), never while the page is hidden or a question is out */
		var off = this.status && this.status.enabled === false, wait = this.watchdogMs != null ? this.watchdogMs : 15000;
		if (wait > 0 && !document.hidden && this.app && document.body.contains(this.app) &&
			now - (this.lastRefresh || 0) > (off ? Math.max(wait, 30000) : wait) &&
			(!this.refreshing || now - this.refreshing > 60000))
			this.refresh().catch(function() {});
	},

	startService: function() {
		var self = this;
		return fs.exec('/etc/init.d/lobbyfence', [ 'restart' ]).catch(function(err) {
			ui.addNotification(null, E('p', {}, errText(err)), 'error');
		}).then(function() {
			return self.refresh();
		});
	},

	testApi: function() {
		var self = this;
		this.apiResult = null;
		return fs.exec('/usr/sbin/lobbyfence', [ 'apitest' ]).then(function(res) {
			try {
				self.apiResult = JSON.parse((res.stdout || '').trim());
			}
			catch (e) {
				self.apiResult = { ok: false, error: (res.stderr || res.stdout || _('no output')).trim() };
			}
		}).catch(function(err) {
			self.apiResult = { ok: false, error: errText(err) };
		}).then(function() {
			return self.refresh();
		});
	},

	runCycle: function() {
		var self = this;
		return fs.exec('/usr/sbin/lobbyfence', [ 'cycle' ]).catch(function(err) {
			ui.addNotification(null, E('p', {}, errText(err)), 'error');
		}).then(function() {
			return self.refresh();
		});
	},

	/* -------------------------------------------------------- debug */

	/* what this browser knows, for the end of the report (no sign-in token: the address without its "#...") */
	browserReport: function() {
		var nav = window.navigator || {}, scr = window.screen || {}, lines = [];
		function iso(t) { try { return new Date(t).toISOString().replace('T', ' ').slice(0, 19) + ' UTC'; } catch (e) { return String(t); } }
		lines.push('time: ' + iso(Date.now()) + ' (browser clock)');
		lines.push('page: ' + location.protocol + '//' + location.host + location.pathname);
		lines.push('router type: ' + (window.LF_PLATFORM || 'openwrt (LuCI)'));
		lines.push('browser: ' + (nav.userAgent || '?'));
		lines.push('screen: ' + scr.width + 'x' + scr.height + ' at ' + (window.devicePixelRatio || 1) + 'x, window ' + window.innerWidth + 'x' + window.innerHeight +
			(('ontouchstart' in window) ? ', touch' : '') + ((window.matchMedia && window.matchMedia('(display-mode: standalone)').matches) ? ', opened from the home screen' : ''));
		lines.push('language: ' + (nav.language || '?') + ', online: ' + (nav.onLine !== false ? 'yes' : 'no'));
		lines.push('map: ' + (this.map ? (this.styleReady ? 'shown' : 'started, style not loaded') : 'not shown') +
			', theme ' + this.themeName + (this.globe ? ', globe' : '') + (this.full ? ', full screen' : '') + ', zone shown: ' + (this.zone || 'none') +
			(this.mapNode && this.mapNode.clientWidth ? ', ' + this.mapNode.clientWidth + 'x' + this.mapNode.clientHeight + ' pixels' + (this.fineRatio ? ' drawn at ' + this.fineRatio + 'x' : '') +
				(this.nameNow ? ', names from ' + this.nameNow[0] : '') : ''));
		lines.push('unsaved changes on the page: ' + (Object.keys(this.dirty || {}).length || uci.staged ? 'yes' : 'no'));
		lines.push('');
		lines.push('problems seen in this browser (newest last):');
		if (!LF_ERRORS.length)
			lines.push('  (none)');
		LF_ERRORS.forEach(function(e) {
			lines.push('  ' + iso(e.t) + ' [' + e.kind + ']' + (e.n > 1 ? ' (' + e.n + ' times)' : '') + ' ' + String(e.msg).replace(/\n/g, '\n    '));
		});
		return lines.join('\n') + '\n';
	},

	openDebug: function() {
		var self = this, report = null, st = this.status, pr = st && st.problems;
		var stateNode = E('p', { 'class': 'lf-debug-state' }, _('Collecting the report on the router…'));
		var preview = E('textarea', { 'class': 'lf-debug-text', 'readonly': 'readonly', 'rows': 10, 'spellcheck': 'false', 'style': 'display:none' });
		var dlButton = E('button', { 'class': 'cbi-button cbi-button-action important lf-debug-dl', 'disabled': 'disabled',
			'click': function() { if (report) self.download(self.debugFileName(), report); } }, _('Download report'));
		var copyButton = E('button', { 'class': 'cbi-button lf-debug-copy', 'disabled': 'disabled',
			'click': function() {
				if (!report) return;
				self.copyText(report).then(function(ok) {
					stateNode.textContent = ok ? _('Copied - paste it into your problem report.') : _('Could not copy here - use Download instead.');
				});
			} }, _('Copy'));
		var clearButton = (pr && pr.crashes > 0 || pr && pr.error) ? E('button', {
			'class': 'cbi-button lf-debug-clear',
			'title': _('Forget the recorded crashes and the last error (after the problem is solved)'),
			'click': function() {
				clearButton.disabled = true;
				fs.exec('/usr/sbin/lobbyfence', [ 'debug', 'clear' ]).then(function() {
					stateNode.textContent = _('Crash records and the last error were cleared.');
					return self.refresh();
				}).catch(function(err) {
					stateNode.textContent = _('Could not clear them: %s').format(errText(err));
					clearButton.disabled = false;
				});
			} }, _('Clear crash records')) : null;

		/* the automatic reports (lobbyfence reports): after a crash or an error, and once a
		   week, with the personal data taken out on the router - on unless switched off here */
		var rep = null;
		var repBox = E('input', { 'type': 'checkbox', 'class': 'lf-reports-auto' });
		var repState = E('div', { 'class': 'lf-muted lf-reports-state', 'style': 'font-size:90%;margin:4px 0' }, '');
		var repHead = E('div', { 'class': 'lf-reports-head', 'style': 'display:none;font-size:90%;margin:8px 0 3px' }, '');
		var repText = E('textarea', { 'class': 'lf-debug-text lf-reports-text', 'readonly': 'readonly', 'rows': 8, 'spellcheck': 'false', 'style': 'display:none' });
		var when = shortWhen;
		function showRep(note) {
			var s = rep, parts = [];
			repBox.checked = !!s.auto;
			if (s.last && s.last_unconfirmed)
				parts.push(_('Delivery unconfirmed on %s. This report will not be resent automatically.').format(when(s.last)));
			else if (s.last && s.last_ok)
				parts.push(_('Last sent %s.').format(when(s.last)));
			else if (s.last)
				parts.push(_('Could not send it on %s - it is tried again later.').format(when(s.last)));
			else
				parts.push(_('None sent yet.'));
			if (s.auto && s.next)
				parts.push(_('The next weekly one around %s.').format(when(s.next)));
			if (!s.auto)
				parts.push(_('Off: nothing is sent by itself.'));
			if (s.id)
				parts.push(_('This router\'s reports are marked %s.').format(s.id));
			repState.textContent = (note ? note + ' ' : '') + parts.join(' ');
		}
		function loadRep(note) {
			return fs.exec('/usr/sbin/lobbyfence', [ 'reports', 'status' ]).then(function(r) {
				var s = JSON.parse(r && r.code === 0 && r.stdout || 'null');
				if (!s || typeof s.auto !== 'number') throw new Error('no');
				rep = s;
				repRow.style.display = '';
				showRep(note);
			}).catch(function() { if (!rep) repRow.style.display = 'none'; });   /* (an older router: not offered) */
		}
		repBox.addEventListener('change', function() {
			var on = repBox.checked;
			repBox.disabled = true;
			fs.exec('/usr/sbin/lobbyfence', [ 'reports', 'auto', on ? 'on' : 'off' ]).then(function(r) {
				if (!r || r.code !== 0) throw new Error(r && (r.stderr || r.stdout) || _('no answer'));
				store('reportsSeen', true);
				return loadRep(on ? _('Switched on.') : _('Switched off.'));
			}).catch(function(err) {
				repBox.checked = !on;
				repState.textContent = _('Could not change that: %s').format(errText(err));
			}).then(function() { repBox.disabled = false; });
		});
		var repSee = E('button', { 'class': 'cbi-button lf-reports-preview', 'click': function() {
			repSee.disabled = true;
			repState.textContent = _('Making the report on the router…');
			fs.exec('/usr/sbin/lobbyfence', [ 'reports', 'preview' ]).then(function(r) {
				if (!r || r.code !== 0 || !r.stdout) throw new Error(r && (r.stderr || r.stdout) || _('no answer'));
				repText.value = r.stdout;
				repText.style.display = '';
				repHead.textContent = nfmt(_('This is what would be sent (%d KB):'), Math.max(1, Math.round(r.stdout.length / 1024)));
				repHead.style.display = '';
				if (rep) showRep();
			}).catch(function(err) {
				repState.textContent = _('Could not make it: %s').format(errText(err));
			}).then(function() { repSee.disabled = false; });
		} }, _('See what is sent'));
		var repSend = E('button', { 'class': 'cbi-button lf-reports-send', 'click': function() {
			repSend.disabled = true;
			repState.textContent = _('Sending…');
			fs.exec('/usr/sbin/lobbyfence', [ 'reports', 'now' ]).then(function(r) {
				if (r && r.code === 2 && (r.stdout || '').trim() === 'unconfirmed') return loadRep();
				if (!r || r.code !== 0) throw new Error(r && (r.stderr || r.stdout) || _('no answer'));
				return loadRep(_('Sent - thank you!'));
			}).catch(function(err) {
				repState.textContent = _('Could not send it: %s').format(errText(err));
			}).then(function() { repSend.disabled = false; });
		} }, _('Send one now'));
		var repRow = E('div', { 'class': 'lf-reports', 'style': 'display:none;border:1px solid rgba(128,128,128,.4);border-radius:6px;padding:8px 10px;margin:0 0 10px' }, [
			E('label', { 'style': 'cursor:pointer;font-weight:600' }, [ repBox, ' ', _('Send reports to LobbyFence by itself') ]),
			E('p', { 'style': 'font-size:90%;margin:4px 0' }, _('When LobbyFence crashes or runs into an error - and once a week - the router sends a report like the one above to LobbyFence\'s maintainer, so problems get fixed sooner. The personal data is taken out on the router first: no home location, regions, zone or device names, and no IP or MAC addresses. Only the maintainer sees the reports.')),
			repState,
			repHead,
			repText,
			E('div', { 'class': 'right' }, [ repSee, ' ', repSend ])
		]);

		ui.showModal(_('Debug report'), [
			E('p', {}, _('If something in LobbyFence is not working right, download this report and attach it to your problem report. It is made on the router right now: its logs, recorded crashes, settings, firewall rules - and what this browser ran into.')),
			E('p', { 'style': 'font-size:90%;opacity:.8' }, _('No passwords, and MAC addresses are partly hidden. It does show your regions and the game servers\' addresses, so look through it before posting it publicly.')),
			(pr && pr.crashes > 0) ? E('p', { 'class': 'lf-warn' }, nfmt(_('Crashes on record: %d (last %s) - their details are in the report.'), pr.crashes, ago(pr.crash_time, self.routerNow()))) : '',   /* ('' and not null: LuCI's releases show an empty item of a list as the word "null") */
			stateNode,
			preview,
			repRow,
			E('div', { 'class': 'right' }, [
				clearButton || '', clearButton ? ' ' : '',
				leaveButton(_('Close')), ' ',
				copyButton, ' ',
				dlButton
			])
		]);

		return L.resolveDefault(fs.exec('/usr/sbin/lobbyfence', [ 'debug' ]).then(function(res) {
			var out = (res && res.stdout) || '';
			if (!out.trim())
				out = '(the router sent no report' + (res && res.code ? ', exit code ' + res.code : '') + ')\n' + ((res && res.stderr) || '');
			else if (res.stderr && res.stderr.trim())
				out += '\n==== Messages while making the report\n' + res.stderr;
			return out;
		}, function(err) {
			noteError('shown', 'debug report: ' + (err && err.message || err));
			return '(could not get the router\'s part of the report: ' + (err && err.message || err) + ')\n';
		}), '').then(function(routerPart) {
			report = routerPart.replace(/\s*$/, '\n') + '\n==== This browser\n' + self.browserReport();
			preview.value = report;
			preview.style.display = '';
			dlButton.disabled = false;
			copyButton.disabled = false;
			stateNode.textContent = nfmt(_('Ready (%d KB). Preview:'), Math.max(1, Math.round(report.length / 1024)));
		}).then(function() { return loadRep(); });   /* (after it: some routers take one request at a time) */
	},

	/* the located servers by game, as a file: downloaded here, imported on another
	   router (or this one after a reset) - those servers then need no lookup */
	openServersFile: function() {
		var self = this, PATH = '/tmp/lobbyfence/servers-import.txt', current = '', busy = false, armedN = 0, polling = false;
		var stateNode = E('p', { 'class': 'lf-debug-state lf-servers-state' }, '');
		var listNode = E('div', { 'class': 'lf-servers-list' }, E('em', {}, _('Looking up the servers saved on the router…')));
		var liveNode = E('p', { 'class': 'lf-muted lf-servers-live', 'style': 'font-size:90%;margin:0 0 6px' }, '');
		var builtinNode = E('div', { 'class': 'lf-servers-builtin' });
		var input = E('input', { 'type': 'file', 'accept': '.txt,text/plain', 'class': 'lf-servers-input', 'style': 'display:none' });
		var paste = E('textarea', { 'class': 'lf-debug-text lf-servers-paste', 'rows': 6, 'spellcheck': 'false',
			'placeholder': _('Paste a servers file here (it starts with "lobbyfence-servers 1")') });
		var pasteBox = E('div', { 'class': 'lf-servers-pastebox', 'style': 'display:none' }, [ paste ]);
		var buttons = [];
		function setBusy(on) { busy = on; buttons.forEach(function(b) { b.disabled = on; }); }
		function fail(what, err) {
			stateNode.textContent = what.format(errText(err || _('no answer')).replace(/^lobbyfence: /, '').trim());
		}
		function isFile(text) { return /^lobbyfence-servers 1\r?$/m.test(text); }

		/* the router's export, read into games -> servers (where each came from: a
		   servers file imported here, or this router - the ones LobbyFence comes with
		   are not in it) */
		function parse(text) {
			var games = [], cur = null;
			String(text).split(/\r?\n/).forEach(function(l) {
				var m;
				if ((m = l.match(/^game ([a-z0-9_]+) ?(.*)$/))) {
					/* (<game>_allports: not seen on the game's own ports) */
					var id = m[1].replace(/_allports$/, ''), p = presetById(id), name = (p && (p.name || p.label)) || m[2] || id;
					cur = { id: m[1], game: name, name: name, unsure: id !== m[1], rows: [] };
					if (cur.unsure) cur.name = _('%s - not confirmed').format(name);
					games.push(cur);
				}
				else if (cur && (m = l.match(/^([0-9a-fA-F:.]+) (-?[0-9.]+) (-?[0-9.]+) ([A-Z][A-Z]|--) ([0-9]+)( imported)?$/)))
					cur.rows.push({ ip: m[1], cc: m[4], ts: +m[5], imported: !!m[6] });
			});
			return games.filter(function(g) { return g.rows.length; });
		}
		/* the router's servers the export left out because LobbyFence comes with them:
		   "# builtin <game> <how many> [<name>]" -> [{ id, n, name }] */
		function leftOut(text) {
			var out = [], re = /^# builtin ([a-z0-9_]+) ([0-9]+) ?(.*?)\r?$/gm, m;
			while ((m = re.exec(String(text)))) {
				var p = presetById(m[1]);
				if (+m[2] > 0)
					out.push({ id: m[1], n: +m[2], name: (p && (p.name || p.label)) || m[3] || m[1] });
			}
			return out;
		}
		function leftList(left) {
			return left.map(function(l) { return nfmt(_('%s: %d'), l.name, l.n); }).join(', ');
		}
		function render(games, left) {
			left = left || [];
			listNode.innerHTML = '';
			if (!games.length) {
				listNode.appendChild(E('p', { 'class': 'lf-servers-empty' }, left.length
					? _('Every server on this router comes with LobbyFence now (%s), so none are listed here: they are under Comes with LobbyFence below, and are not downloaded or sent again. Servers it finds that LobbyFence does not have yet show up here.').format(leftList(left))
					: _('No located servers saved yet. Play a little (or import a file), and the servers LobbyFence does not come with already show up here.')));
				return;
			}
			var leftBy = {};
			left.forEach(function(l) { leftBy[l.id] = l; });
			var now = self.routerNow(), MAX = 300;
			games.forEach(function(g) {
				var imp = g.rows.filter(function(r) { return r.imported; }).length, cc = {}, top;
				g.rows.forEach(function(r) { cc[r.cc] = (cc[r.cc] || 0) + 1; });
				top = Object.keys(cc).sort(function(a, b) { return cc[b] - cc[a]; }).slice(0, 4)
					.map(function(c) { return (c === '--' ? '?' : c) + ' ' + cc[c]; }).join(', ');
				var rows = g.rows.slice().sort(function(a, b) { return b.ts - a.ts; });
				var picks = [], delSel;
				function picked() { return picks.filter(function(c) { return c.checked; }).map(function(c) { return c.value; }); }
				function updatePicked() {
					var n = picked().length;
					delSel.disabled = busy || !n;
					delSel.reset(n ? nfmt(_('Delete selected (%d)'), n) : _('Delete selected'));
					all.checked = n > 0 && n === picks.length;
					all.indeterminate = n > 0 && n < picks.length;
				}
				var all = E('input', { 'type': 'checkbox', 'class': 'lf-servers-all', 'title': _('Select all'), 'change': function() {
					picks.forEach(function(c) { c.checked = all.checked; });
					updatePicked();
				} });
				var table = E('table', { 'class': 'lf-servers-table' }, [
					E('tr', {}, [ E('th', {}, all), E('th', {}, _('Server')), E('th', {}, _('Country')), E('th', {}, _('Last seen')), E('th', {}, _('From')) ])
				].concat(rows.slice(0, MAX).map(function(r) {
					var c = E('input', { 'type': 'checkbox', 'class': 'lf-servers-pick', 'value': r.ip, 'change': updatePicked });
					picks.push(c);
					return E('tr', { 'class': r.imported ? 'lf-imp' : '' }, [
						E('td', {}, c),
						E('td', { 'class': 'lf-mono' }, E('label', { 'style': 'cursor:pointer', 'click': function(ev) { if (ev.target.tagName !== 'INPUT') { c.checked = !c.checked; updatePicked(); } } }, r.ip)),
						E('td', {}, r.cc === '--' ? '?' : r.cc),
						E('td', {}, ago(r.ts, now)), E('td', {}, r.imported ? _('imported') : _('this router'))
					]);
				})));
				delSel = confirmButton('lf-servers-delsel', _('Delete selected'), function() {
					var ips = picked();
					return { ask: nfmt(_('Click again to delete %d server(s)'), ips.length),
						explain: nfmt(_('This deletes the %d chosen server(s) from the %s list - and from the zones set to %s (they are learned again if they show up). The rest of the list stays.'), ips.length, g.name, g.game),
						head: [ 'remove-servers', g.id ], ips: ips };
				});
				delSel.disabled = true;
				listNode.appendChild(E('details', { 'class': 'lf-servers-game', 'data-game': g.id }, [
					E('summary', {}, [
						E('strong', {}, g.name), ' - ',
						E('span', { 'class': 'lf-servers-count' }, nfmt(_('%d server(s)'), g.rows.length)),
						E('span', { 'class': 'lf-muted' }, ' (' + nfmt(_('%d from this router, %d imported'), g.rows.length - imp, imp) + (top ? ' · ' + top : '') + ')'),
						leftBy[g.id] ? E('span', { 'class': 'lf-muted lf-servers-builtin-n' }, ' - ' + nfmt(_('%d more come with LobbyFence'), leftBy[g.id].n)) : ''
					]),
					g.unsure ? E('p', { 'class': 'lf-muted lf-servers-unsure', 'style': 'font-size:90%;margin:4px 0' }, _('Not seen on the game\'s own ports yet, so other programs\' servers - voice chat, launchers - can be among these. They are never sent to LobbyFence. One that the game uses on its own ports moves to the game\'s list by itself.')) : '',
					table,
					rows.length > MAX ? E('p', { 'class': 'lf-muted' }, nfmt(_('…and %d more - Download or Copy to get them all.'), rows.length - MAX)) : '',
					E('div', { 'class': 'lf-servers-actions', 'style': 'margin-top:4px' }, [
						delSel, ' ',
						confirmButton('lf-servers-remove', _('Remove this list'), function() {
							return { ask: nfmt(_('Click again to delete %d server(s)'), g.rows.length),
								explain: _('This deletes the %s list: its kept and imported locations, and the servers learned by zones set to %s (they are learned and looked up again while you play). Whitelists, blacklists and regions stay.').format(g.name, g.game),
								head: [ 'remove-servers', g.id ], ips: [] };
						})
					])
				]));
			});
			/* games whose servers here all come with LobbyFence now: said, not listed */
			var rest = left.filter(function(l) { return !games.some(function(g) { return g.id === l.id; }); });
			if (rest.length)
				listNode.appendChild(E('p', { 'class': 'lf-muted lf-servers-builtin-rest', 'style': 'font-size:90%;margin:6px 0 0' },
					_('Not listed, as LobbyFence comes with them now: %s.').format(leftList(rest))));
		}
		/* a delete button that asks once more first (a second click within 6 s);
		   what(): { ask, explain, head, ips } for the router's remove-servers */
		function confirmButton(cls, text, what) {
			var armed = null, timer = null, b;
			b = E('button', { 'class': 'cbi-button cbi-button-negative ' + cls, 'click': function(ev) {
				ev.preventDefault();
				if (busy || b.disabled) return;
				if (!armed) {
					armed = what();
					armedN++;
					b.textContent = armed.ask;
					stateNode.textContent = armed.explain;
					timer = window.setTimeout(function() { armed = null; armedN--; b.textContent = b.label; }, 6000);
					return;
				}
				var job = armed;
				window.clearTimeout(timer);
				armed = null;
				armedN--;
				setBusy(true);
				stateNode.textContent = _('Removing…');
				execList('/usr/sbin/lobbyfence', job.head, job.ips).then(function(all) {
					var r = all[all.length - 1];
					if (!r || r.code !== 0)
						throw new Error(r && (r.stderr || r.stdout) || _('no answer'));
					stateNode.textContent = removedText(all);
					return load(openGame()).catch(function() {});
				}).catch(function(err) { fail(_('Could not remove it: %s'), err); }).then(function() { setBusy(false); });
			} }, text);
			b.label = text;
			b.reset = function(t) { b.label = t; if (!armed) b.textContent = t; };
			return b;
		}
		function openGame() {
			var d = listNode.querySelector('details[open]');
			return d ? d.getAttribute('data-game') : null;
		}
		/* the game servers LobbyFence comes with: read-only (they are part of LobbyFence) */
		function renderBuiltin(games) {
			builtinNode.innerHTML = '';
			if (!games.length)
				return;
			builtinNode.appendChild(E('h5', {}, _('Comes with LobbyFence')));
			builtinNode.appendChild(E('p', { 'class': 'lf-muted', 'style': 'font-size:90%;margin:0 0 6px' }, _('Game servers every LobbyFence knows from the start. When your device plays on one, it is placed on the map straight away, with no lookup. They are part of LobbyFence, so they are not added to the lists above, not saved or sent with them, and there is nothing to delete here.')));
			games.forEach(function(g) {
				var cc = g.cc, n = 0, MAX = 500;
				if (!Object.keys(cc).length)
					g.rows.forEach(function(r) { cc[r.cc] = (cc[r.cc] || 0) + 1; });
				Object.keys(cc).forEach(function(c) { n += cc[c]; });
				var top = Object.keys(cc).sort(function(a, b) { return cc[b] - cc[a]; }).slice(0, 4)
					.map(function(c) { return (c === '--' ? '?' : c) + ' ' + cc[c]; }).join(', ');
				/* by country, the busiest first, then as listed */
				var rows = g.rows.map(function(r, i) { return { r: r, i: i }; }).sort(function(a, b) {
					return cc[b.r.cc] - cc[a.r.cc] || (a.r.cc < b.r.cc ? -1 : a.r.cc > b.r.cc ? 1 : 0) || a.i - b.i;
				}).map(function(x) { return x.r; });
				builtinNode.appendChild(E('details', { 'class': 'lf-builtin-game', 'data-game': g.id }, [
					E('summary', {}, [
						E('strong', {}, g.name), ' - ',
						E('span', { 'class': 'lf-servers-count' }, nfmt(_('%d server(s)'), n)),
						top ? E('span', { 'class': 'lf-muted' }, ' (' + top + ')') : ''
					]),
					E('table', { 'class': 'lf-servers-table' }, [
						E('tr', {}, [ E('th', {}, _('Server')), E('th', {}, _('Country')) ])
					].concat(rows.slice(0, MAX).map(function(r) {
						return E('tr', {}, [ E('td', { 'class': 'lf-mono' }, r.ip), E('td', {}, r.cc === '--' ? '?' : r.cc) ]);
					}))),
					n > Math.min(MAX, rows.length) ? E('p', { 'class': 'lf-muted' }, nfmt(_('+%d more'), n - Math.min(MAX, rows.length))) : ''
				]));
			});
		}
		/* the router's builtin-servers: "lobbyfence-builtin 1", "game <id> <name>", "count
		   <country> <how many>" and then the first ones, "<address> <country>" a line (before
		   1.5.2 all of them and no counts, before 1.4.8 a whole servers file: read too) */
		function parseBuiltin(text) {
			var games = [], cur = null;
			if (!/^lobbyfence-(builtin|servers) 1\r?$/m.test(String(text)))
				return games;
			String(text).split(/\r?\n/).forEach(function(l) {
				var m;
				if ((m = l.match(/^game ([a-z0-9_]+) ?(.*)$/))) {
					var p = presetById(m[1]);
					cur = { id: m[1], name: (p && (p.name || p.label)) || m[2] || m[1], rows: [], cc: {} };
					games.push(cur);
				}
				else if (cur && (m = l.match(/^count ([A-Z][A-Z]|--) ([0-9]+)$/)))
					cur.cc[m[1]] = +m[2];
				else if (cur && (m = l.match(/^([0-9a-fA-F:.]+) (?:-?[0-9.]+ -?[0-9.]+ )?([A-Z][A-Z]|--)(?: [0-9]+)?$/)))
					cur.rows.push({ ip: m[1], cc: m[2] });
			});
			return games.filter(function(g) { return g.rows.length; });
		}
		function loadBuiltin() {
			return fs.exec('/usr/sbin/lobbyfence', [ 'builtin-servers' ]).then(function(r) {
				renderBuiltin(parseBuiltin(r && r.code === 0 && r.stdout || ''));
			}).catch(function() { renderBuiltin([]); });   /* (an older router: just not shown) */
		}
		function load(keepOpen) {
			return fs.exec('/usr/sbin/lobbyfence', [ 'export' ]).then(function(r) {
				var text = r && r.stdout || '';
				if (!r || r.code !== 0 || !isFile(text))
					throw new Error(r && (r.stderr || r.stdout) || _('no answer'));
				current = text;
				var games = parse(text);
				render(games, leftOut(text));
				if (keepOpen) {
					var d = listNode.querySelector('details[data-game="' + keepOpen + '"]');
					if (d) d.open = true;
				}
				return games;
			});
		}
		function count(games) {
			return games.reduce(function(n, g) { return n + g.rows.length; }, 0);
		}
		/* while the window is open the lists follow the router - the servers learned while
		   you play - every 10 s (on ASUS every 30 s: each refresh there is a request through
		   the router's add-on settings file); not while something is being done here,
		   servers are ticked or the browser tab is in the background */
		function servers(text) { return String(text).replace(/^#(?! builtin ).*\n?/gm, ''); }
		function quiet() { return busy || armedN > 0 || !!listNode.querySelector('.lf-servers-pick:checked'); }
		var followMs = self.serversFollowMs != null ? self.serversFollowMs : MERLIN ? 30000 : 10000;
		var follow = followMs > 0 && window.setInterval(function() {
			if (!document.body.contains(listNode)) { window.clearInterval(follow); return; }
			if (document.hidden || polling || quiet() || !current)
				return;
			polling = true;
			fs.exec('/usr/sbin/lobbyfence', [ 'export' ]).then(function(r) {
				var text = r && r.code === 0 && r.stdout || '';
				if (!isFile(text) || !document.body.contains(listNode))
					return;
				liveNode.textContent = _('Updates by itself while this is open - last checked %s.').format(new Date().toLocaleTimeString(pageLocale()));
				if (servers(text) === servers(current) || quiet())
					return;
				whenReleased(listNode, 'servers file', function() {
					if (quiet()) return;
					var open = openGame(), scroll = listNode.scrollTop, d;
					current = text;
					render(parse(text), leftOut(text));
					if (open && (d = listNode.querySelector('details[data-game="' + open + '"]')))
						d.open = true;
					listNode.scrollTop = scroll;
				});
			}).catch(function() {}).then(function() { polling = false; });
		}, followMs);
		function sendFile(text) {
			if (!isFile(text)) { stateNode.textContent = _('That is not a LobbyFence servers file (made with Download servers or Copy).'); return; }
			if (text.length > 1024 * 1024) { stateNode.textContent = _('That is too big (more than 1 MB).'); return; }
			setBusy(true);
			stateNode.textContent = _('Sending it to the router…');
			var msg;
			fs.write(PATH, text).then(function() {
				return fs.exec('/usr/sbin/lobbyfence', [ 'import-servers', PATH ]);
			}).then(function(r) {
				if (!r || r.code !== 0)
					throw new Error(r && (r.stderr || r.stdout) || _('no answer'));
				msg = String(r.stdout || '').trim().replace(/\n/g, ' - ');
				stateNode.textContent = msg;
				paste.value = '';
				return load().catch(function() {});
			}).catch(function(err) { fail(_('Could not import it: %s'), err); }).then(function() { setBusy(false); });
		}

		var dl = E('button', { 'class': 'cbi-button cbi-button-action important lf-servers-dl', 'click': function() {
			setBusy(true);
			stateNode.textContent = _('Collecting the servers on the router…');
			load().then(function(games) {
				self.download(self.serversFileName(), current);
				var n = count(games);
				stateNode.textContent = (n ? nfmt(_('Downloaded %d server(s) with their locations, for %d game(s).'), n, games.length)
					: leftOut(current).length ? _('Downloaded - but every server on this router comes with LobbyFence already, so the file has none: every LobbyFence has them.')
					: _('Downloaded - but no located servers yet. Play a little first, then download again.'))
					+ ' ' + _('If the browser blocks it as an insecure download (it does that on http:// router pages), choose Keep - or use Copy.');
			}).catch(function(err) { fail(_('Could not download them: %s'), err); }).then(function() { setBusy(false); });
		} }, _('Download servers'));
		var cp = E('button', { 'class': 'cbi-button lf-servers-copy', 'click': function() {
			setBusy(true);
			load().then(function(games) {
				return self.copyText(current).then(function(ok) {
					stateNode.textContent = ok ? nfmt(_('Copied %d server(s) - paste them into a message or a text file, and import them with Paste on the other router.'), count(games))
						: _('Could not copy here - use Download servers.');
				});
			}).catch(function(err) { fail(_('Could not copy them: %s'), err); }).then(function() { setBusy(false); });
		} }, _('Copy'));
		var im = E('button', { 'class': 'cbi-button lf-servers-import', 'click': function() { input.click(); } }, _('Import a file…'));
		var ps = E('button', { 'class': 'cbi-button lf-servers-pastebtn', 'click': function() {
			if (pasteBox.style.display === 'none') { pasteBox.style.display = ''; ps.textContent = _('Import pasted text'); paste.focus(); return; }
			sendFile(String(paste.value || ''));
		} }, _('Paste…'));
		/* Send to LobbyFence: what may be shared (see shareServers) is copied and the
		   maintainer's form opens to paste it into - after showing what goes */
		var shareInfo = E('p', { 'class': 'lf-servers-shareinfo', 'style': 'margin:6px 0' }, '');
		var shareGo = E('button', { 'class': 'cbi-button cbi-button-action lf-servers-sendgh', 'click': function() {
			var s = shareServers(current);
			if (!s.n) return;
			/* copied first (the browser allows that only in the click), then the form opens */
			self.copyText(s.text).then(function(ok) {
				if (!ok) self.download(self.shareFileName(), s.text);
				stateNode.textContent = (ok ? _('Copied. In the form that opened, paste it into the box (Ctrl+V, or Cmd+V on a Mac) and press Submit. Thank you!')
					: _('Could not copy here, so it was downloaded as %s: open it, select all, copy, then paste it into the box in the form that opened and press Submit. Thank you!').format(self.shareFileName()));
			});
			self.openWindow(SHARE_URL);
			shareBox.style.display = 'none';
		} }, _('Copy and open the form'));
		var shareBox = E('div', { 'class': 'lf-servers-sharebox', 'style': 'display:none;border:1px solid rgba(128,128,128,.4);border-radius:6px;padding:8px 10px;margin:6px 0' }, [
			shareInfo,
			E('p', { 'class': 'lf-muted', 'style': 'font-size:90%;margin:6px 0' }, _('It goes privately to LobbyFence\'s maintainer through a form (no account needed): nobody else sees it, and it is deleted once its servers are added. Only the game servers\' addresses and locations go - nothing about you, your devices or your regions. Addresses outside the game-server networks LobbyFence knows are left out, so no player\'s own address is sent - for a peer-to-peer game only its login and matchmaking servers go - and so are servers that were imported or come with LobbyFence.')),
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'cbi-button', 'click': function() { shareBox.style.display = 'none'; } }, _('Cancel')), ' ',
				shareGo
			])
		]);
		var share = E('button', { 'class': 'cbi-button lf-servers-share', 'click': function() {
			var s = shareServers(current);
			if (!current) { stateNode.textContent = _('Still reading the servers on the router - try again in a moment.'); return; }
			if (!s.n) {
				shareBox.style.display = 'none';
				stateNode.textContent = s.known
					? _('Nothing new to send: the game servers here were imported. The ones your router finds itself can be sent.')
					: leftOut(current).length ? _('Nothing new to send: the servers your router has found come with LobbyFence already. New ones it finds can be sent.')
					: _('Nothing to send yet: your router has found no game servers for the listed games that LobbyFence does not come with already (for a peer-to-peer game, only its login and matchmaking servers can go).');
				return;
			}
			shareInfo.textContent = nfmt(_('%d server(s) for %s will be sent.'), s.n, s.games.map(function(g) {
				return ((presetById(g.id) || {}).label || g.label) + ' (' + fmtNum(g.n) + ')';
			}).join(', ')) + (s.left ? ' ' + nfmt(_('%d address(es) are left out.'), s.left) : '') +
				(s.known ? ' ' + nfmt(_('%d imported server(s) are left out too.'), s.known) : '') +
				(s.more ? ' ' + nfmt(_('%d more than fit in one go - send again later for those.'), s.more) : '');
			shareBox.style.display = '';
		} }, _('Send to LobbyFence…'));
		/* zones whose finds never go: Any game, Custom - which game their servers are
		   for is not known, and the list everyone gets must be right. And a word on
		   the peer-to-peer games: only their own servers go, never the players */
		function unsharedNote() {
			var on = uci.sections('lobbyfence', 'zone').filter(function(z) { return z.enabled !== '0'; });
			var zs = on.filter(function(z) { return !shareableGame(z.game || ''); });
			/* (a listed game, but every port: what it finds can be other programs' servers) */
			var every = on.filter(function(z) { return shareableGame(z.game || '') && zoneAllPorts(z); });
			var p2p = on.filter(function(z) { var g = shareableGame(z.game || ''); return peerGame(g) && !zoneAllPorts(z); });
			if (!zs.length && !every.length && !p2p.length)
				return '';
			var names = function(l) { return l.map(function(z) { return '\u201c' + zoneShown(z, z['.name']) + '\u201d'; }).join(', '); };
			var all = zs.length + every.length === on.length, parts = [];
			if (zs.length || every.length)
				parts.push(E('strong', {}, all ? _('Nothing is sent from your zones as they are set now.') : _('Not every zone\'s servers are sent.')));
			if (p2p.length)
				parts.push(parts.length ? ' ' : '', (p2p.length === 1 ? _('Zone %s is a game played peer-to-peer.') : _('Zones %s are games played peer-to-peer.')).format(names(p2p)), ' ',
					_('In a match you play the other players\' consoles or PCs directly - their addresses change with every match and help nobody else, so they are never sent. Only the game\'s own servers that it finds, like its login and matchmaking servers, are sent.'));
			if (zs.length)
				parts.push(' ', (zs.length === 1 ? _('Zone %s is set to Any game or Custom ports.')
					: _('Zones %s are set to Any game or Custom ports.')).format(names(zs)), ' ',
					_('LobbyFence cannot tell which game the servers they find are for, so it never sends them - the shared server list has to be right. To send them, choose the game you play as the zone\'s game (Change… next to Game).'));
			if (every.length)
				parts.push(' ', (every.length === 1 ? _('Zone %s watches every server port (1024-65535), so other programs\' servers - voice chat, launchers - can be among what it finds.')
					: _('Zones %s watch every server port (1024-65535), so other programs\' servers - voice chat, launchers - can be among what they find.')).format(names(every)), ' ',
					_('LobbyFence cannot tell which of those are the game\'s, so it never sends them. To send them, narrow the zone\'s ports to the game\'s own (Ports… next to Game).'));
			return E('p', { 'class': 'lf-servers-unshared', 'style': 'font-size:90%;margin:6px 0;padding:6px 8px;border-left:3px solid ' +
				(zs.length || every.length ? '#e0a030;background:rgba(224,160,48,.1)' : '#6a9fd8;background:rgba(106,159,216,.1)') }, parts);
		}
		/* ...or by itself once a day (the router sends what is new: lobbyfence share-servers) */
		var autoBox = E('input', { 'type': 'checkbox', 'class': 'lf-servers-auto' });
		var autoState = E('span', { 'class': 'lf-muted lf-servers-autostate', 'style': 'font-size:90%' }, '');
		var autoRow = E('div', { 'class': 'lf-servers-autorow', 'style': 'display:none;margin:4px 0 6px' }, [
			E('label', { 'style': 'cursor:pointer' }, [ autoBox, ' ', _('Send new ones by itself, once a day') ]), ' ',
			autoState
		]);
		var when = shortWhen;
		function showAuto(s) {
			autoBox.checked = !!s.auto;
			var parts = [];
			if (s.last)
				parts.push(!s.last_ok ? _('could not send on %s - tries again later').format(when(s.last))
					: s.last_n ? nfmt(_('sent %d server(s) on %s'), s.last_n, when(s.last))
					: _('nothing new on %s').format(when(s.last)));
			if (s.auto && s.next)
				parts.push(_('next around %s').format(when(s.next)));
			if (!s.auto && s.pending)
				parts.push(nfmt(_('%d new server(s) found that could go'), s.pending));
			autoState.textContent = parts.length ? '(' + parts.join('; ') + ')' : '';
		}
		function loadAuto() {
			return fs.exec('/usr/sbin/lobbyfence', [ 'share-servers', 'status' ]).then(function(r) {
				var s = JSON.parse(r && r.code === 0 && r.stdout || 'null');
				if (!s || typeof s.auto !== 'number') throw new Error('no');
				autoRow.style.display = '';
				showAuto(s);
			}).catch(function() { autoRow.style.display = 'none'; });   /* (an older router: not offered) */
		}
		autoBox.addEventListener('change', function() {
			var on = autoBox.checked;
			autoBox.disabled = true;
			fs.exec('/usr/sbin/lobbyfence', [ 'share-servers', 'auto', on ? 'on' : 'off' ]).then(function(r) {
				if (!r || r.code !== 0) throw new Error(r && (r.stderr || r.stdout) || _('no answer'));
				stateNode.textContent = on ? _('The router now sends the new game servers it finds to LobbyFence once a day (the first time within the hour) - the same ones Send to LobbyFence would, and only those not sent before.')
					: _('The router no longer sends the servers it finds.');
				return loadAuto();
			}).catch(function(err) {
				autoBox.checked = !on;
				fail(_('Could not change that: %s'), err);
			}).then(function() { autoBox.disabled = false; });
		});
		var shareRow = E('div', { 'class': 'lf-servers-sharerow', 'style': 'margin:8px 0 4px' }, [
			share, ' ',
			E('span', { 'class': 'lf-muted', 'style': 'font-size:90%' }, _('Send the game servers you found, so everyone gets them in the next version.')),
			autoRow,
			unsharedNote()
		]);
		buttons = [ dl, cp, im, ps, share, shareGo ];
		input.addEventListener('change', function() {
			var f = input.files && input.files[0];
			if (!f) return;
			if (f.size > 1024 * 1024) { stateNode.textContent = _('That file is too big (more than 1 MB).'); input.value = ''; return; }
			var rd = new FileReader();
			rd.onload = function() { input.value = ''; sendFile(String(rd.result || '')); };
			rd.onerror = function() { stateNode.textContent = _('Could not read that file.'); input.value = ''; };
			rd.readAsText(f);
		});
		ui.showModal(_('Servers file'), [
			E('p', {}, _('Every server LobbyFence has located, by game, with where it is. Share them with another router - or keep them for after a reset - and those servers are known straight away, without asking the geolocation service again.')),
			listNode,
			liveNode,
			builtinNode,
			shareRow,
			shareBox,
			E('p', { 'style': 'font-size:90%;opacity:.8' }, _('Holds the game servers\' addresses and locations only - nothing about your devices, your address or your regions. Importing adds locations; it does not change your zones or what they block.')),
			pasteBox,
			stateNode,
			input,
			E('div', { 'class': 'right' }, [
				leaveButton(_('Close')), ' ',
				ps, ' ', im, ' ', cp, ' ', dl
			])
		]);
		load().catch(function(err) {
			listNode.innerHTML = '';
			fail(_('Could not read the servers on the router: %s'), err);
		}).then(loadBuiltin).then(loadAuto);
	},

	serversFileName: function() {
		var d = new Date(), p = function(n) { return (n < 10 ? '0' : '') + n; };
		return 'lobbyfence-servers-' + d.getFullYear() + p(d.getMonth() + 1) + p(d.getDate()) + '.txt';
	},

	shareFileName: function() {
		var d = new Date(), p = function(n) { return (n < 10 ? '0' : '') + n; };
		return 'lobbyfence-share-' + d.getFullYear() + p(d.getMonth() + 1) + p(d.getDate()) + '.txt';
	},

	openWindow: function(url) {
		window.open(url, '_blank', 'noopener');
	},

	debugFileName: function() {
		var d = new Date(), p = function(n) { return (n < 10 ? '0' : '') + n; };
		return 'lobbyfence-debug-' + (window.LF_PLATFORM || 'openwrt') + '-' + d.getFullYear() + p(d.getMonth() + 1) + p(d.getDate()) +
			'-' + p(d.getHours()) + p(d.getMinutes()) + '.txt';
	},

	/* ------------------------------------------------------ regions */

	/* the shapes as map features: `areas` to fill, `edges` to draw round them
	 * (a circle's edge is not its area's outline when a pole is inside) */
	regionFeatures: function() {
		var sel = this.selected || {}, areas = [], edges = [];
		function add(kind, idx, rings, edge) {
			var props = { kind: kind, idx: idx, sel: sel.kind === kind && sel.idx === idx ? 1 : 0 };
			areas.push({ type: 'Feature', geometry: { type: 'Polygon', coordinates: rings }, properties: props });
			edges.push({ type: 'Feature', geometry: { type: 'MultiLineString', coordinates: edge }, properties: props });
		}
		(this.circles[this.zone] || []).forEach(function(c, idx) {
			var s = circleShape(c);
			add('circle', idx, s.rings, s.edge);
		});
		(this.polygons[this.zone] || []).forEach(function(pts, idx) {
			var ring = pts.concat([ pts[0] ]);
			add('polygon', idx, [ ring ], [ ring ]);
		});
		return { areas: areas, edges: edges };
	},

	/* ------------------------------------------------------------ home */

	home: function() {
		var v = String(uci.get('lobbyfence', 'globals', 'home') || '').split(','), lat = +v[0], lon = +v[1];
		if (v.length !== 2 || !isFinite(lat) || !isFinite(lon) || lat < -90 || lat > 90 || lon < -180 || lon > 180)
			return null;
		return { lat: lat, lon: lon, label: uci.get('lobbyfence', 'globals', 'home_label') || _('Home') };
	},

	/* the pin at home: shown unless switched off (the distances stay) */
	homePin: function() {
		return uci.get('lobbyfence', 'globals', 'home_pin') !== '0';
	},

	setHomePin: function(on) {
		if (!uci.get('lobbyfence', 'globals'))
			uci.add('lobbyfence', 'globals', 'globals');
		if (on) uci.unset('lobbyfence', 'globals', 'home_pin');
		else uci.set('lobbyfence', 'globals', 'home_pin', '0');
		if (!on) this.closeHomePopup();
		this.stage();
		this.drawHome();
		if (!on)
			this.flashNotice(_('The distances from home stay. View shows the pin again.'));
	},

	homeKm: function(s) {
		var h = this.home();
		return h && s.lat != null ? distanceKm(h.lat, h.lon, s.lat, s.lon) : null;
	},

	/* Home is drawn inside the map (a symbol layer), not as an HTML marker: page
	 * styles can then never paint a box around it, and it moves with the map. */
	drawHome: function() {
		var h = this.homePin() ? this.home() : null, map = this.map;
		if (!map || !this.styleReady || !map.getSource)
			return;
		var color = homeColor(this.theme()), img = 'lf-pin-' + color.replace('#', '');
		var data = { type: 'FeatureCollection', features: h ? [ { type: 'Feature',
			properties: { label: h.label || '' }, geometry: { type: 'Point', coordinates: [ h.lon, h.lat ] } } ] : [] };

		if (!map.getSource('lf-home'))
			map.addSource('lf-home', { type: 'geojson', data: data });
		else
			map.getSource('lf-home').setData(data);

		function addLayer() {
			if (map.getLayer('lf-home'))
				return;
			map.addLayer({ id: 'lf-home', type: 'symbol', source: 'lf-home',
				layout: { 'icon-image': img, 'icon-anchor': 'bottom', 'icon-allow-overlap': true, 'icon-ignore-placement': true } });
		}
		if (map.hasImage && map.hasImage(img))
			return addLayer();
		/* rasterise the pin once per colour at 2x for sharp edges */
		var pic = new Image(68, 68);
		pic.onload = function() {
			if (map.hasImage && !map.hasImage(img))
				map.addImage(img, pic, { pixelRatio: 2 });
			addLayer();
		};
		pic.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(pinSvg(color, 68, true));
	},

	/* the home pin clicked: its popup - Delete / Backspace (or the button) removes it */
	openHomePopup: function() {
		var self = this, h = this.home(), pop;
		if (!h || !this.map || !this.ml)
			return;
		if (this.selected)
			this.select(null);   /* (so Delete means the home pin, not a shape) */
		this.closeHomePopup();
		pop = this.homePopup = sharpCard(new this.ml.Popup({ closeButton: true, maxWidth: '260px', offset: [ 0, -32 ], className: 'lf-homepop' }))
			.setLngLat([ h.lon, h.lat ])
			.setDOMContent(E('div', {}, [
				E('strong', {}, _('Home')), E('div', { 'class': 'lf-sm' }, [ h.label ]),
				E('button', { 'class': 'lf-btn lf-sm lf-homedel', 'title': _('Remove the home pin (Delete key)'),
					'click': function(ev) { ev.preventDefault(); self.removeHome(); } }, _('Remove home')), ' ',
				E('button', { 'class': 'lf-btn lf-sm lf-homedel', 'title': _('The distances from home stay. View shows the pin again.'),
					'click': function(ev) { ev.preventDefault(); self.setHomePin(false); } }, _('Hide pin')), ' ',
				E('button', { 'class': 'lf-btn lf-sm lf-homedel',
					'click': function(ev) { ev.preventDefault(); self.closeHomePopup(); self.openHome(); } }, _('Change…'))
			]))
			.addTo(this.map);
		pop.on('close', function() { if (self.homePopup === pop) self.homePopup = null; });
	},

	closeHomePopup: function() {
		var p = this.homePopup;
		this.homePopup = null;
		if (p) p.remove();
	},

	removeHome: function() {
		this.closeHomePopup();
		this.setHome(null);
	},

	/* A circle around a place, in the zone shown: `km` its radius (left out: a new
	   one starts at the usual size, one already there keeps its own). Matched at the
	   precision saved in the zone: the same place twice is the same circle. The
	   caller stages it. */
	placeCircle: function(p, km) {
		var list = this.zone && this.circles[this.zone], i;
		if (!p || !list) return false;
		i = list.findIndex(function(c) {
			return +c.lat.toFixed(4) === +p.lat.toFixed(4) &&
				+wrapLon(c.lon).toFixed(4) === +wrapLon(p.lon).toFixed(4);
		});
		if (i < 0)
			i = list.push({ lat: p.lat, lon: p.lon, r: km || DEFAULT_RADIUS_KM }) - 1;
		else if (km)
			list[i].r = km;
		this.dirty[this.zone] = true;
		if (this.drawMode === 'circle') this.setDrawMode(null);
		this.select('circle', i);
		this.fitTo(circleBounds(list[i]));
		this.drawServers();
		return true;
	},

	writeHome: function(lat, lon, label) {
		if (!uci.get('lobbyfence', 'globals'))
			uci.add('lobbyfence', 'globals', 'globals');
		if (lat == null) {
			[ 'home', 'home_label', 'home_pin' ].forEach(function(o) { uci.unset('lobbyfence', 'globals', o); });
			return;
		}
		uci.set('lobbyfence', 'globals', 'home', (+lat).toFixed(5) + ',' + (+lon).toFixed(5));
		uci.set('lobbyfence', 'globals', 'home_label', String(label || '').slice(0, 120));
	},

	setHome: function(lat, lon, label) {
		this.writeHome(lat, lon, label);
		if (lat != null)
			uci.unset('lobbyfence', 'globals', 'home_pin');   /* (a pin hidden before: the new place is shown) */
		this.stage();
		this.drawHome();
		this.renderServers();
		this.refreshPopup();
		if (lat != null)
			this.flyTo([ +lon, +lat ], 6);
	},

	/* ZIP / postal code or place name -> Photon (OpenStreetMap search made for typing ahead) */
	geocode: function(text) {
		var q = String(text || '').trim();
		var url = 'https://photon.komoot.io/api/?limit=6&q=' + encodeURIComponent(q);
		var lang = String(navigator.language || 'en').slice(0, 2).toLowerCase();
		if (/^(en|de|fr|it)$/.test(lang)) url += '&lang=' + lang;
		return fetch(url, { headers: { 'Accept': 'application/json' } }).then(function(res) {
			if (!res.ok) throw new Error('HTTP ' + res.status);
			return res.json();
		}).then(function(data) {
			var seen = {};
			return ((data && data.features) || []).map(function(f) {
				var p = f.properties || {}, c = (f.geometry && f.geometry.coordinates) || [];
				var parts = [ p.postcode && p.postcode !== p.name ? p.postcode : null, p.name, p.city !== p.name ? p.city : null,
					p.state, p.country ].filter(function(x) { return x; });
				return { lat: +c[1], lon: +c[0], label: parts.join(', ') };
			}).filter(function(r) {
				if (!isFinite(r.lat) || !isFinite(r.lon) || !r.label || seen[r.label]) return false;
				return (seen[r.label] = true);
			});
		});
	},

	/* full address lookup (house numbers etc.) - OpenStreetMap Nominatim, one request per search */
	geocodeFull: function(text) {
		var url = 'https://nominatim.openstreetmap.org/search?format=jsonv2&limit=6&q=' + encodeURIComponent(String(text || '').trim());
		return fetch(url, { headers: { 'Accept': 'application/json' } }).then(function(res) {
			if (!res.ok) throw new Error('HTTP ' + res.status);
			return res.json();
		}).then(function(list) {
			return (list || []).map(function(r) {
				return { lat: +r.lat, lon: +r.lon, label: String(r.display_name || '') };
			}).filter(function(r) { return isFinite(r.lat) && isFinite(r.lon) && r.label; });
		});
	},

	/* finding a place: a box to type in, its suggestions below; onPick gets the one chosen */
	placeSearch: function(onPick) {
		var self = this, timer = null, seq = 0;
		var input = E('input', { 'class': 'cbi-input-text lf-place', 'style': 'flex:1 1 12em;width:auto;min-width:0', 'placeholder': _('ZIP code, city or address'), 'enterkeyhint': 'search' });
		var results = E('div', { 'style': 'margin:.6em 0;max-height:240px;overflow:auto' });
		var msg = E('p', { 'style': 'min-height:1.2em;margin:.3em 0' });

		/* suggestions while typing: after a short pause, newest answer wins */
		function show(list, my, full) {
			if (my !== seq) return;   /* an older answer arrived late */
			results.innerHTML = '';
			msg.textContent = list.length ? _('Pick your location:')
				: (full ? _('Nothing found - check the spelling, or add the town.') : _('Nothing found yet.'));
			list.forEach(function(r) {
				results.appendChild(E('button', {
					'class': 'cbi-button lf-suggest', 'style': 'display:block;width:100%;text-align:left;margin:.2em 0;white-space:normal',
					'type': 'button', 'click': function() { onPick(r); }
				}, [ r.label ]));
			});
		}

		/* Enter / Search: exact address lookup, merged with the quick suggestions */
		function fullSearch() {
			var q = input.value.trim(), my = ++seq;
			window.clearTimeout(timer);
			timer = null;
			if (!q) return;
			msg.textContent = _('Searching for the exact address…');
			Promise.all([
				self.geocodeFull(q).catch(function() { return []; }),
				self.geocode(q).catch(function() { return []; })
			]).then(function(r) {
				var seen = {}, list = r[0].concat(r[1]).filter(function(x) {
					var k = x.lat.toFixed(4) + ',' + x.lon.toFixed(4);
					return seen[k] ? false : (seen[k] = true);
				}).slice(0, 8);
				show(list, my, true);
			});
		}

		function search() {
			var q = input.value.trim(), my = ++seq;
			window.clearTimeout(timer);
			timer = null;
			if (q.length < 3) {
				results.innerHTML = '';
				msg.textContent = q ? _('Keep typing…') : '';
				return;
			}
			msg.textContent = _('Searching…');
			self.geocode(q).then(function(list) {
				show(list, my, false);
			}).catch(function(err) {
				if (my === seq)
					msg.textContent = _('Search failed (%s). Your browser needs internet access.').format(err.message);
			});
		}
		input.addEventListener('input', function() {
			window.clearTimeout(timer);
			timer = window.setTimeout(search, 350);
		});
		input.addEventListener('keydown', function(ev) {
			var first = results.querySelector('button');
			if (ev.key === 'Enter') {
				ev.preventDefault();
				ev.stopPropagation();
				fullSearch();
			}
			else if (ev.key === 'ArrowDown' && first) { ev.preventDefault(); first.focus(); }
		});

		return { input: input, node: E('div', {}, [
			E('p', { 'style': 'margin:0 0 .5em' }, _('Type your ZIP code, city or address, then pick it from the list.')),
			E('div', { 'style': 'display:flex;gap:.5em;flex-wrap:wrap' }, [
				input, E('button', { 'class': 'cbi-button cbi-button-action', 'type': 'button', 'click': function(ev) { ev.preventDefault(); fullSearch(); } }, _('Search'))
			]),
			msg, results,
			E('p', { 'style': 'margin:.3em 0' }, _('Not in the list? Type the full address and press Search.')),
			E('p', { 'style': 'font-size:80%;opacity:.65;margin:.3em 0' }, _('Only what you type here is sent, to find the place. Search by Photon and OpenStreetMap, © OpenStreetMap contributors.'))
		]) };
	},

	/* a circle's place and size: home when it is known, or one searched for - which can
	   become home (the distances), with its pin or without */
	locationPicker: function() {
		var self = this, h = this.home(), place = h ? { lat: h.lat, lon: h.lon, label: h.label, home: true } : null;
		var search = this.placeSearch(function(r) { choose(r); });
		var name = E('strong', { 'class': 'lf-loc-place' }), change = E('button', { 'class': 'cbi-button lf-loc-change', 'type': 'button',
			'click': function(ev) { ev.preventDefault(); choose(null); search.input.focus(); } }, _('Change…'));
		var chosen = E('div', { 'class': 'lf-loc-row' }, [ name, change ]);
		var size = E('input', { 'type': 'number', 'class': 'cbi-input-text lf-loc-size', 'min': 1, 'step': 'any', 'aria-label': _('Radius'), 'value': String(this.distanceValue(DEFAULT_RADIUS_KM)) });
		var save = E('input', { 'type': 'checkbox', 'class': 'lf-loc-save', 'change': function() { if (!save.checked) pin.checked = false; } });
		var pin = E('input', { 'type': 'checkbox', 'class': 'lf-loc-pin', 'change': function() { if (pin.checked) save.checked = true; } });
		var saveRow = E('label', {}, [ save, E('span', {}, _('Save as my home location - shows how far away each server is')) ]);
		var ticks = E('div', {}, [ saveRow, E('label', {}, [ pin, E('span', {}, _('Show a pin here')) ]) ]);
		function choose(p) {
			place = p;
			name.textContent = p ? (p.home ? _('Home') + ' · ' : '') + p.label : '';
			chosen.style.display = ticks.style.display = p ? '' : 'none';
			search.node.style.display = p ? 'none' : '';
			saveRow.style.display = p && p.home ? 'none' : '';
			save.checked = !!(p && p.home);
			pin.checked = !!(p && p.home && self.homePin());
		}
		choose(place);
		return {
			place: function() { return place; },
			km: function() {
				var v = parseFloat(size.value);
				return isFinite(v) && v > 0 ? Math.min(20000, Math.max(1, self.distanceUnit === 'mi' ? v * KM_PER_MILE : v)) : 0;
			},
			/* what is wrong with the choice, as a text ('' when it can be used) */
			problem: function() { return !place ? _('Pick a location first.') : !this.km() ? _('Enter the size of the circle.') : ''; },
			/* home and its pin as ticked (the caller stages it) */
			apply: function() {
				if (!place || !(place.home || save.checked)) return;
				if (!place.home) self.writeHome(place.lat, place.lon, place.label);
				if (pin.checked) uci.unset('lobbyfence', 'globals', 'home_pin');
				else uci.set('lobbyfence', 'globals', 'home_pin', '0');
				self.drawHome();
				self.renderServers();
			},
			focus: function() { if (!place) search.input.focus(); },
			node: E('div', { 'class': 'lf-loc' }, [ search.node, chosen,
				E('div', { 'class': 'lf-loc-row', 'style': 'margin-top:.6em' }, [ E('span', {}, _('Radius')), size, E('span', {}, this.distanceUnit) ]), ticks ])
		};
	},

	/* Add circle → Around a location… */
	openCircleAt: function() {
		var self = this, zone = this.zone, pick = this.locationPicker(), error = E('p', { 'class': 'lf-bad', 'style': 'min-height:1.2em;margin:.3em 0' });
		if (!zone)
			return;
		ui.showModal(_('Circle around a location'), [
			E('p', {}, _('Servers inside the circle are allowed. You can move or resize it on the map afterwards.')),
			pick.node, error,
			E('div', { 'class': 'right' }, [
				leaveButton(_('Cancel')), ' ',
				E('button', { 'class': 'cbi-button cbi-button-positive important lf-loc-add', 'click': function(ev) {
					ev.preventDefault();
					if ((error.textContent = pick.problem()))
						return;
					ui.hideModal();
					if (zone !== self.zone) return;
					pick.apply();
					self.placeCircle(pick.place(), pick.km());
					self.stage();
				} }, _('Add circle'))
			])
		]);
		window.setTimeout(function() { pick.focus(); }, 50);
	},

	openHome: function() {
		var self = this, h = this.home();
		var search = this.placeSearch(function(r) { ui.hideModal(); self.setHome(r.lat, r.lon, r.label); });

		ui.showModal(_('Home location'), [
			E('p', {}, h ? [ _('Current home: '), E('strong', {}, [ h.label ]) ] : _('Set where you are, so you can see it on the map and how far away each server is.')),
			search.node,
			E('div', { 'class': 'right' }, [
				h ? E('button', { 'class': 'cbi-button', 'click': function() {
					ui.hideModal();
					if (!self.homePin()) self.setHomePin(true);
					self.flyTo([ h.lon, h.lat ], 6);
				} }, _('Show home')) : '', ' ',
				h ? E('button', { 'class': 'cbi-button cbi-button-remove', 'click': function() { ui.hideModal(); self.setHome(null); } }, _('Remove home')) : '', ' ',
				leaveButton(_('Close'))
			])
		]);
		window.setTimeout(function() { search.input.focus(); }, 50);
	},


	/* ---------------------------------------------- select / move / delete */

	select: function(kind, idx) {
		if (kind)
			this.closeHomePopup();
		var same = this.selected && kind && this.selected.kind === kind && this.selected.idx === idx;
		this.selected = kind ? { kind: kind, idx: idx } : null;
		this.updateAlignPrompt();
		if (same) {
			this.updateRegionSource();
			this.renderRegions();
		}
		else
			this.drawRegions();   /* moves the handles to the newly selected shape */
	},

	deleteSelected: function() {
		var sel = this.selected, list;
		if (!sel || !this.zone)
			return false;
		list = sel.kind === 'circle' ? this.circles[this.zone] : this.polygons[this.zone];
		if (!list || !list[sel.idx])
			return false;
		list.splice(sel.idx, 1);
		this.selected = null;
		this.regionsChanged();
		this.drawServers();
		return true;
	},

	/* press on a shape and drag it somewhere else (a plain click just selects it) */
	startShapeDrag: function(ev) {
		var self = this, map = this.map, f, kind, idx, shape, orig, touch, moved = false;
		if (this.drawMode || !ev.features || !ev.features.length)
			return;
		/* pressing a corner / circle handle drags that handle, not the whole shape */
		var tgt = ev.originalEvent && ev.originalEvent.target;
		if (tgt && tgt.closest && tgt.closest('.maplibregl-marker'))
			return;
		if (ev.point && (ev.type === 'touchstart' ? this.serverNear(ev.point)
			: map.queryRenderedFeatures && map.queryRenderedFeatures(ev.point, { layers: SERVER_DOTS }).length))
			return;   /* a server dot on top wins (for a finger: one right beside it too) */
		f = ev.features[0];
		kind = f.properties.kind; idx = +f.properties.idx;
		shape = kind === 'circle' ? (this.circles[this.zone] || [])[idx] : (this.polygons[this.zone] || [])[idx];
		if (!shape)
			return;
		if (ev.type === 'touchstart' && this.touchScroll()) {
			/* on a phone one finger over a shape moves the map (a region often
			   covers most of it): a tap selects the shape (bindLayerEvents), its handles
			   move it. (Not already as the finger lands: every move of the map from
			   inside a circle selected it, its handles over the servers there) */
			this.tapShape = !this.selected || this.selected.kind !== kind || this.selected.idx !== idx ? { kind: kind, idx: idx, at: Date.now() } : null;
			return;
		}
		if (ev.preventDefault)
			ev.preventDefault();   /* no map panning while moving the shape */
		this.select(kind, idx);
		orig = JSON.parse(JSON.stringify(shape));
		touch = ev.type === 'touchstart';

		function clampLat(l) { return Math.max(-85, Math.min(85, l)); }
		function move(e) {
			if (!moved && ev.point && e.point && Math.abs(e.point.x - ev.point.x) + Math.abs(e.point.y - ev.point.y) < 4)
				return;
			if (!moved) {
				moved = true;
				self.markers.forEach(function(m) { m.remove(); });
				self.markers = [];
			}
			var dx = e.lngLat.lng - ev.lngLat.lng, dy = mercDeg(clampLat(e.lngLat.lat)) - mercDeg(clampLat(ev.lngLat.lat));
			if (kind === 'circle') {
				shape.lon = wrapLon(orig.lon + dx);
				shape.lat = clampLat(invMercDeg(mercDeg(clampLat(orig.lat)) + dy));
			}
			else {
				orig.forEach(function(p, i) { shape[i] = [ p[0] + dx, clampLat(invMercDeg(mercDeg(p[1]) + dy)) ]; });
			}
			self.updateRegionSource();
			if (kind === 'circle')
				self.showCircleNumbers(idx);
		}
		function up() {
			map.off(touch ? 'touchmove' : 'mousemove', move);
			if (moved) {
				if (kind === 'polygon')
					self.polygons[self.zone][idx] = normalizePolygon(shape);
				self.regionsChanged();
				self.drawServers();
			}
		}
		map.on(touch ? 'touchmove' : 'mousemove', move);
		map.once(touch ? 'touchend' : 'mouseup', up);
	},

	updateRegionSource: function() {
		if (!this.map || !this.styleReady || !this.map.getSource('lf-circles'))
			return;
		var f = this.regionFeatures();
		this.map.getSource('lf-circles').setData({ type: 'FeatureCollection', features: f.areas });
		if (this.map.getSource('lf-edges'))
			this.map.getSource('lf-edges').setData({ type: 'FeatureCollection', features: f.edges });
	},

	/* a circle's numbers in the panel follow its handles while they are dragged
	   (they stayed at the old size until the handle was let go) */
	showCircleNumbers: function(ci) {
		var c = (this.circles[this.zone] || [])[ci], row = c && this.regionSec && this.regionSec.querySelector('.lf-crow[data-ci="' + ci + '"]');
		if (!row)
			return;
		[ [ '.lf-lat', numShow(c.lat, 4, 4) ], [ '.lf-lon', numShow(wrapLon(c.lon), 4, 4) ], [ '.lf-rad', numShow(this.distanceValue(c.r)) ] ].forEach(function(f) {
			var el = row.querySelector(f[0]);
			if (el && el !== document.activeElement)
				el.value = f[1];
		});
	},

	/* a handle: the visible dot inside a target that is finger-sized on touch screens */
	handleElement: function(kind) {
		var self = this, c = this.theme().overlay.circle, ring = this.theme().dark ? '#000' : '#fff', edge = kind === 'edge';
		var el = E('div', {
			'class': 'lf-handle lf-h-' + kind + (kind === 'vertex' ? ' lf-vertex' : ''),
			'title': kind === 'vertex' ? (this.coarse() ? _('Drag to move - hold to remove') : _('Drag to move - right-click to remove')) : '',
			'style': 'cursor:' + (edge ? 'ew-resize' : 'move') + ';touch-action:none'
		}, [ E('div', { 'class': 'lf-hdot', 'style': edge ? 'background:' + ring + ';border:2px solid ' + c : 'background:' + c + ';border:2px solid ' + ring }) ]);
		/* one finger moves the map on phones: while a finger is on a handle, the map
		   holds still (the handle moves, not the map under it as well) */
		function still() {
			var dp = self.map && self.map.dragPan;
			if (dp && dp.isEnabled()) { dp.disable(); self.panHeld = true; }
		}
		function release() {
			window.setTimeout(function() {
				if (self.panHeld && self.map && self.map.dragPan) { self.map.dragPan.enable(); self.panHeld = false; }
			}, 0);
		}
		el.addEventListener('touchstart', still, { passive: true });
		el.addEventListener('touchend', release);
		el.addEventListener('touchcancel', release);
		return el;
	},

	/* a touch screen is the main pointer (bigger targets, tap wording) */
	coarse: function() {
		try { return !!(window.matchMedia && window.matchMedia('(pointer: coarse)').matches); } catch (e) { return false; }
	},

	regionsChanged: function() {
		this.dirty[this.zone] = true;
		this.drawRegions();
		this.stage();
		this.updateAlignPrompt();
	},

	/* write the edited regions of a zone into the uci changeset */
	writeRegions: function(zone) {
		if (!uci.get('lobbyfence', zone))
			return;
		var list = (this.circles[zone] || []).map(formatCircle);
		var polys = (this.polygons[zone] || []).map(formatPolygon);
		if (list.length)
			uci.set('lobbyfence', zone, 'circle', list);
		else
			uci.unset('lobbyfence', zone, 'circle');
		if (polys.length)
			uci.set('lobbyfence', zone, 'polygon', polys);
		else
			uci.unset('lobbyfence', zone, 'polygon');
	},

	/* uci.save() reloads the config from the router when it is done, which drops
	 * anything set while it was running: note those edits and redo them */
	saveUci: function() {
		var self = this;
		this.inFlight = [];
		return uci.save().then(function(r) {
			var redo = self.inFlight;
			self.inFlight = null;
			if (redo.length) {
				redo.forEach(function(fn) { fn(); });
				self.stage();
			}
			return r;
		}, function(err) { self.inFlight = null; throw err; });
	},

	/* Every change is saved right away (staged, like LuCI's "Save" button),
	 * so nothing is lost when switching tabs; it takes effect on Save & Apply. */
	stage: function(now) {
		var self = this;
		window.clearTimeout(this.stageTimer);
		this.saving = true;
		this.updateNotice();
		if (!now)
			return new Promise(function(resolve) {
				self.stageTimer = window.setTimeout(function() { resolve(self.stage(true)); }, 400);
			});
		var dirty = this.dirty;
		this.dirty = {};
		Object.keys(dirty).forEach(function(zone) { self.writeRegions(zone); });
		this.saveChain = (this.saveChain || Promise.resolve()).then(function() {
			return self.saveUci();
		}).then(function() {
			self.pendingApply = true;
			if (ui.changes && typeof ui.changes.init === 'function')
				try { ui.changes.init(); } catch (e) {}
		}).catch(function(err) {
			Object.keys(dirty).forEach(function(z) { self.dirty[z] = true; });
			ui.addNotification(null, E('p', {}, _('Could not save the change: %s').format(errText(err))), 'error');
		}).then(function() {
			self.saving = false;
			self.updateNotice();
		});
		return this.saveChain;
	},

	drawRegions: function() {
		var self = this, ml = this.ml, list = this.circles[this.zone] || [], polys = this.polygons[this.zone] || [];

		this.markers.forEach(function(m) { m.remove(); });
		this.markers = [];
		this.syncCircleHandles = null;
		this.renderRegions();

		if (!this.map || !this.styleReady) {
			this.renderServers();
			return;
		}

		this.updateRegionSource();

		/* saved shapes are drawn as clear outlines; only the selected one gets handles */
		var sel = this.selected || {};
		list.forEach(function(c, ci) {
			if (sel.kind !== 'circle' || sel.idx !== ci)
				return;
			/* the edge handle stays where it was let go (a big circle's east is
			   not on its right on a flat map - it jumped there) */
			var key = self.zone + '/' + ci, hb = self.edgeBearing && self.edgeBearing.key === key ? self.edgeBearing.b : 90;
			/* (all of the handle on the map, also zoomed out: half its size and a little) */
			var room = self.globe ? 1 : Math.max(1, Math.min(10, 16 * 360 / (512 * Math.pow(2, self.fitZoom()))));
			var centre = new ml.Marker({ element: self.handleElement('centre'), draggable: true })
				.setLngLat([ c.lon, c.lat ]).addTo(self.map);
			var edge = new ml.Marker({ element: self.handleElement('edge'), draggable: true })
				.setLngLat(circleHandle(c, hb, false, room)).addTo(self.map);

			self.syncCircleHandles = function(edited) {
				if (edited !== c) return;
				centre.setLngLat([ c.lon, c.lat ]);
				edge.setLngLat(circleHandle(c, hb, false, room));
			};
			centre.on('drag', function() {
				var p = centre.getLngLat();
				c.lat = Math.max(-85, Math.min(85, p.lat));
				c.lon = wrapLon(p.lng);
				edge.setLngLat(circleHandle({ lat: c.lat, lon: p.lng, r: c.r }, hb, false, room));
				self.updateRegionSource();
				self.showCircleNumbers(ci);
			});
			/* the handle follows the mouse over the panel too, off the map's side
			   (the panel lets it through until it is let go) */
			edge.on('dragstart', function() {
				var ends = [ 'pointerup', 'pointercancel', 'mouseup', 'touchend', 'touchcancel' ];
				function off() {
					ends.forEach(function(n) { window.removeEventListener(n, off, true); });
					/* (after the map has got the mouse button's "up" - not the panel) */
					window.setTimeout(function() { self.app.classList.remove('lf-pulling'); }, 0);
				}
				self.app.classList.add('lf-pulling');
				ends.forEach(function(n) { window.addEventListener(n, off, true); });
			});
			edge.on('drag', function() {
				var p = edge.getLngLat();
				/* up to taking in the whole map: close to that, or dragged off the map once
				   the circle is as wide as the world, it does (its far corners can't be
				   reached with the handle) */
				var t = circleThrough(c, p.lat, p.lng), all = circleCoverKm(c);
				c.r = Math.max(1, t.r >= 0.95 * all || t.out || self.pulledOut(c, p, t.r) ? all : t.r);
				self.updateRegionSource();
				self.showCircleNumbers(ci);
			});
			edge.on('dragend', function() {
				var p = edge.getLngLat();
				self.edgeBearing = { key: key, b: circleThrough(c, p.lat, p.lng).a };
			});
			[ centre, edge ].forEach(function(m) {
				/* redraw after MapLibre has finished with the handle (it is replaced) */
				m.on('dragend', function() { window.setTimeout(function() { self.regionsChanged(); self.drawServers(); }, 0); });
			});
			self.markers.push(centre, edge);
		});

		polys.forEach(function(pts, pi) {
			if (sel.kind !== 'polygon' || sel.idx !== pi)
				return;
			var vms = [];
			pts.forEach(function(p, vi) {
				var el = self.handleElement('vertex'), links = null, dragging = false;
				var m = new ml.Marker({ element: el, draggable: true }).setLngLat(p).addTo(self.map);
				vms.push(m);
				/* straight edges stay straight: the neighbouring corners follow */
				m.on('dragstart', function() {
					dragging = true;
					holdEnd();   /* moving it, not removing it */
					var n = pts.length, a = (vi + n - 1) % n, b = (vi + 1) % n;
					links = [ [ a, alignedKind(pts[a], pts[vi]) ], [ b, alignedKind(pts[vi], pts[b]) ] ];
				});
				m.on('drag', function() {
					var q = m.getLngLat(), lat = Math.max(-85, Math.min(85, q.lat));
					pts[vi] = [ q.lng, lat ];
					(links || []).forEach(function(l) {
						if (l[1] === 'h') pts[l[0]][1] = lat;
						else if (l[1] === 'v') pts[l[0]][0] = q.lng;
						if (l[1]) vms[l[0]].setLngLat(pts[l[0]]);
					});
					self.updateRegionSource();
				});
				m.on('dragend', function() {
					self.polygons[self.zone][pi] = normalizePolygon(pts);
					/* redraw after MapLibre has finished with the handle (it is replaced) */
					window.setTimeout(function() { self.regionsChanged(); self.drawServers(); }, 0);
				});
				function removeCorner() {
					if (el.lfRemoved || pts.length <= 3)
						return false;
					el.lfRemoved = true;
					pts.splice(vi, 1);
					self.polygons[self.zone][pi] = normalizePolygon(pts);
					self.regionsChanged();
					self.drawServers();
					return true;
				}
				el.addEventListener('contextmenu', function(ev) {
					ev.preventDefault();
					removeCorner();
				});
				/* holding a finger still on a corner removes it (iPhones have no contextmenu) */
				var hold = null, hx = 0, hy = 0;
				function holdEnd(ev) {
					window.clearTimeout(hold); hold = null; el.classList.remove('lf-pressing');
					/* the finger lifting after a removal lands on the map (the handle is
					   gone): that tap must not deselect the shape */
					if (ev && ev.type === 'touchend' && el.lfRemoved)
						self.swallowClickUntil = Date.now() + 700;
				}
				el.addEventListener('touchstart', function(ev) {
					if (!ev.touches || ev.touches.length !== 1) return holdEnd(ev);
					hx = ev.touches[0].clientX; hy = ev.touches[0].clientY;
					el.classList.add('lf-pressing');
					hold = window.setTimeout(function() {
						hold = null;
						el.classList.remove('lf-pressing');
						if (el.lfRemoved || dragging)
							return;
						if (removeCorner()) {
							try { if (navigator.vibrate) navigator.vibrate(15); } catch (e) {}
						}
						else if (pts.length <= 3)
							self.flashNotice(_('A polygon needs at least 3 corners.'));
					}, 650);
				}, { passive: true });
				el.addEventListener('touchmove', function(ev) {
					var t = ev.touches && ev.touches[0];
					if (hold && t && Math.abs(t.clientX - hx) + Math.abs(t.clientY - hy) > 8) holdEnd();
				}, { passive: true });
				el.addEventListener('touchend', holdEnd);
				el.addEventListener('touchcancel', holdEnd);
				self.markers.push(m);
			});

			/* a handle in the middle moves the whole polygon (on phones one finger on
			   the shape scrolls the page, so this is the way to move it there) */
			var cx = 0, cy = 0;
			pts.forEach(function(p) { cx += p[0]; cy += mercDeg(Math.max(-85, Math.min(85, p[1]))); });
			cx /= pts.length; cy /= pts.length;
			var mid = new ml.Marker({ element: self.handleElement('centre'), draggable: true })
				.setLngLat([ cx, invMercDeg(cy) ]).addTo(self.map);
			/* (measured from where the handle was put, not from "dragstart": MapLibre
			   fires that only after the finger has already moved a little) */
			var orig = null, start = mid.getLngLat();
			mid.on('dragstart', function() {
				orig = pts.map(function(p) { return [ p[0], p[1] ]; });
			});
			mid.on('drag', function() {
				if (!orig) return;
				var q = mid.getLngLat(), dx = q.lng - start.lng;
				var dy = mercDeg(Math.max(-85, Math.min(85, q.lat))) - mercDeg(Math.max(-85, Math.min(85, start.lat)));
				orig.forEach(function(p, i) {
					pts[i] = [ p[0] + dx, Math.max(-85, Math.min(85, invMercDeg(mercDeg(Math.max(-85, Math.min(85, p[1]))) + dy))) ];
					if (vms[i]) vms[i].setLngLat(pts[i]);
				});
				self.updateRegionSource();
			});
			mid.on('dragend', function() {
				self.polygons[self.zone][pi] = normalizePolygon(pts);
				window.setTimeout(function() { self.regionsChanged(); self.drawServers(); }, 0);
			});
			self.markers.push(mid);
		});

		this.drawServers();
		this.renderServers();
	},

	/* Keep the Region inputs mounted while typing. The outline and handles
	   follow each valid edit immediately. Batch the heavier server list work. */
	circleEdited: function(c) {
		var self = this;
		this.dirty[this.zone] = true;
		this.updateRegionSource();
		if (this.syncCircleHandles) this.syncCircleHandles(c);
		this.updateCircleNote();
		this.stage();
		window.clearTimeout(this.circleServerTimer);
		this.circleServerTimer = window.setTimeout(function() {
			self.drawServers();
			self.renderServers();
			self.refreshPopup();
		}, 100);
	},

	renderRegions: function() {
		var self = this, list = this.circles[this.zone] || [], polys = this.polygons[this.zone] || [], sec = this.regionSec;
		var total = list.length + polys.length;

		var miles = this.distanceUnit === 'mi';
		function num(c, key, step, min, max, title) {
			var r = key === 'r';
			function value() { return r ? self.distanceValue(c.r) : key === 'lon' ? wrapLon(c.lon) : c.lat; }
			return numBox({
				value: value(), min: min, max: max, step: step,
				minD: r ? 0 : 4, maxD: r ? 0 : 4, cls: 'lf-input lf-' + (r ? 'rad' : key), title: title,
				live: function(v) {
					/* Match formatCircle's whole-kilometre storage before previewing. */
					var next = r ? Math.min(Math.round(miles ? v * KM_PER_MILE : v), circleCoverKm(c)) : v;
					if (next !== c[key]) {
						c[key] = next;
						self.circleEdited(c);
					}
					return value();
				}
			});
		}

		function remove(arr, idx) {
			return E('button', {
				'class': 'lf-btn lf-sm', 'title': _('Remove'),
				'click': function(ev) { ev.preventDefault(); ev.stopPropagation(); arr.splice(idx, 1); self.selected = null; self.regionsChanged(); }
			}, '×');
		}

		var sel = this.selected || {};
		function rowAttrs(kind, idx, extra) {
			var a = {
				'class': 'lf-crow' + (extra || '') + (sel.kind === kind && sel.idx === idx ? ' lf-sel' : ''),
				'click': function(ev) {
					if (/^(INPUT|BUTTON)$/.test(ev.target.tagName) || ev.target.closest('.lf-coord')) return;
					self.select(kind, idx);
				}
			};
			if (kind === 'circle')
				a['data-ci'] = idx;   /* (showCircleNumbers finds the row by it) */
			return a;
		}

		sec.innerHTML = '';
		sec.appendChild(E('div', { 'class': 'lf-sechead' }, [
			E('h4', {}, [ _('Region'), total ? E('span', {}, '(' + fmtNum(total) + ')') : '' ]),
			E('span', { 'class': 'lf-seg lf-units', 'role': 'group', 'aria-label': _('Distance units') },
				[ 'km', 'mi' ].map(function(unit) {
					var active = self.distanceUnit === unit, label = unit === 'mi' ? _('Miles') : _('Kilometres');
					return E('button', {
						'type': 'button', 'class': 'lf-btn' + (active ? ' lf-on' : ''), 'data-unit': unit,
						'title': label, 'aria-label': label, 'aria-pressed': String(active),
						'click': function() {
							if (self.distanceUnit === unit) return;
							self.distanceUnit = unit;
							store('distanceUnit', unit);
							self.renderRegions();
							self.renderServers();
							self.refreshPopup();
							sec.querySelector('[data-unit="' + unit + '"]').focus({ preventScroll: true });
						}
					}, unit);
				}))
		]));

		if (!this.zone) {
			sec.appendChild(E('div', { 'class': 'lf-muted lf-sm' }, _('Create a zone first.')));
			return;
		}
		if (!total) {
			sec.appendChild(E('div', { 'class': 'lf-muted lf-sm' }, this.countries.length
				? _('No circles or polygons - only the listed countries are allowed.')
				: _('Nothing drawn yet. Use Add circle or Draw polygon.')));
			this.renderListsSummary(sec);
			return;
		}

		sec.appendChild(E('div', { 'class': 'lf-circles' }, list.map(function(c, idx) {
			return E('div', rowAttrs('circle', idx), [
				E('span', {
					'class': 'lf-num', 'title': _('Show on map'),
					'click': function() { self.select('circle', idx); self.fitTo(circleBounds(c)); }
				}, '○' + (idx + 1)),
				E('label', { 'class': 'lf-coord' }, [ E('span', {}, _('Latitude')), num(c, 'lat', 1, -90, 90, _('Latitude')) ]),
				E('label', { 'class': 'lf-coord' }, [ E('span', {}, _('Longitude')), num(c, 'lon', 1, -180, 180, _('Longitude')) ]),
				E('span', { 'class': 'lf-radius-label' }, _('Radius')),
				num(c, 'r', 1, 1, self.distanceValue(40075), miles ? _('Radius (mi) - east-west, at its middle') : _('Radius (km) - east-west, at its middle')),
				E('span', { 'class': 'lf-muted lf-sm lf-radius-unit' }, self.distanceUnit),
				remove(list, idx)
			]);
		}).concat(polys.map(function(pts, idx) {
			return E('div', rowAttrs('polygon', idx, ' lf-poly'), [
				E('span', {
					'class': 'lf-num', 'title': _('Show on map'),
					'click': function() { self.select('polygon', idx); self.fitTo(polygonBounds(pts)); }
				}, '▱' + (idx + 1)),
				E('span', { 'class': 'lf-sm', 'style': 'flex:1' }, nfmt(_('Polygon, %d corners'), pts.length)),
				E('button', {
					'class': 'lf-btn lf-sm', 'title': _('Make every edge straight - the shape becomes a square / rectangle'),
					'click': function(ev) {
						ev.preventDefault();
						self.straightenSelected(idx);
					}
				}, _('Straighten')),
				remove(polys, idx)
			]);
		}))));
		sec.appendChild(E('div', { 'class': 'lf-muted lf-sm', 'style': 'margin-top:4px' },
			this.selected ? (this.touchScroll()
				? (this.selected.kind === 'circle' ? _('Selected - drag the middle handle to move it, the edge handle to resize it; × in its row removes it.')
					: _('Selected - drag the middle handle to move it, its corners to reshape it; hold a corner to remove it; × in its row removes it.'))
				: _('Selected - drag its handles to reshape, drag it to move it, Delete removes it, Esc deselects.'))
				: this.touchScroll() ? _('Tap a shape to edit it (handles appear). One finger moves the map, two fingers zoom; swipe beside the map to scroll the page.')
				: _('Click a shape to edit it (handles appear); drag a shape to move it.')));
		this.updateCircleNote();
		this.renderListsSummary(sec);
	},

	/* circles are round on the flat map; on the globe a big one is not */
	updateCircleNote: function() {
		var sec = this.regionSec, sel = this.selected, note = sec.querySelector('.lf-stretch');
		var big = sel && sel.kind === 'circle' && (this.circles[this.zone] || [])[sel.idx];
		if (!big || big.r < BIG_CIRCLE_KM || !this.globe) {
			if (note) note.remove();
		}
		else if (!note)
			sec.appendChild(E('div', { 'class': 'lf-muted lf-sm lf-stretch', 'style': 'margin-top:4px' },
				_('Circles are round on the flat map, which the router goes by. On the globe a big one looks squeezed on its side toward the pole.')));
	},

	/* ----------------------------------------------- whitelist / blacklist */

	renderListsSummary: function(sec) {
		var self = this, r = this.rules || { allow: [], block: [] };
		if (!this.zone || !uci.get('lobbyfence', this.zone))
			return;
		sec.appendChild(E('div', { 'class': 'lf-line lf-sm', 'style': 'margin-top:8px' }, [
			E('span', { 'class': 'lf-muted' }, nfmt(_('Whitelist: %d · Blacklist: %d'), (r.allow || []).length, (r.block || []).length)),
			E('button', {
				'class': 'lf-btn lf-sm', 'style': 'margin-left:auto',
				'click': function(ev) { ev.preventDefault(); self.openLists('allow'); }
			}, _('Manage lists…'))
		]));
	},

	listText: function(kind) {
		var sec = uci.get('lobbyfence', this.zone) || {}, list = (this.rules || {})[kind] || [];
		return [
			'# LobbyFence ' + (kind === 'allow' ? 'whitelist (always allowed)' : 'blacklist (always blocked)'),
			'# zone: ' + (sec.label || this.zone) + ' - exported ' + new Date().toISOString().slice(0, 10),
			'# one address or subnet per line; lines starting with # are ignored'
		].concat(list).join('\n') + '\n';
	},

	download: function(name, text) {
		var url = URL.createObjectURL(new Blob([ text ], { type: 'text/plain' }));
		var a = E('a', { 'href': url, 'download': name, 'style': 'display:none' });
		document.body.appendChild(a);
		a.click();
		window.setTimeout(function() { URL.revokeObjectURL(url); a.remove(); }, 1000);
	},

	copyText: function(text) {
		/* the clipboard API needs https; LuCI is often plain http, so fall back */
		var ta = E('textarea', { 'style': 'position:fixed;left:-9999px;top:0' });
		ta.value = text;
		document.body.appendChild(ta);
		ta.select();
		var ok = false;
		try { ok = document.execCommand('copy'); } catch (e) {}
		ta.remove();
		if (ok || !navigator.clipboard)
			return Promise.resolve(ok);
		return navigator.clipboard.writeText(text).then(function() { return true; }, function() { return false; });
	},

	openLists: function(kind) {
		var self = this, zone = this.zone, sec = uci.get('lobbyfence', zone) || {}, msg;
		var body = E('div');
		var fileInput = E('input', { 'type': 'file', 'accept': '.txt,.csv,.list,text/plain', 'style': 'display:none' });
		var replace = E('input', { 'type': 'checkbox' });
		var addBox = E('textarea', { 'class': 'cbi-input-textarea', 'rows': 3, 'style': 'width:100%',
			'placeholder': _('Addresses or subnets, e.g. 80.20.0.1 or 2a00:1450::/32 - several at once are fine') });

		function setMsg(text, bad) {
			msg.textContent = text || '';
			msg.classList.toggle('lf-bad', !!bad);
		}

		/* add (or replace with) a list of addresses on the router - live */
		function apply(list, doReplace) {
			var cur = (self.rules || {})[kind] || [], drop, p = Promise.resolve();
			if (!list.length)
				return Promise.resolve(setMsg(_('No valid addresses found.'), true));
			if (doReplace) {
				drop = cur.filter(function(a) { return list.indexOf(a) < 0; });
				if (drop.length)
					p = p.then(function() { return self.setRule('unlist', drop); });
			}
			return p.then(function() { return self.setRule(kind, list); }).then(function() {
				draw();
				setMsg(nfmt(_('%d address(es) applied.'), list.length));
			});
		}

		function draw() {
			var list = (self.rules || {})[kind] || [];
			body.innerHTML = '';
			body.appendChild(E('div', { 'class': 'cbi-tabmenu', 'style': 'margin-bottom:.8em' }, [ 'allow', 'block' ].map(function(k) {
				return E('li', { 'class': 'tabmenu-item-' + k + (k === kind ? ' cbi-tab' : ' cbi-tab-disabled') }, E('a', {
					'href': '#', 'click': function(ev) { ev.preventDefault(); kind = k; setMsg(''); draw(); }
				}, (k === 'allow' ? _('Whitelist') : _('Blacklist')) + ' (' + fmtNum(((self.rules || {})[k] || []).length) + ')'));
			})));
			body.appendChild(E('p', { 'style': 'opacity:.8' }, kind === 'allow'
				? _('Always allowed, wherever they are located - also in strict mode. Use it for login, matchmaking and relay servers.')
				: _('Always blocked, even inside your region.')));
			body.appendChild(E('div', { 'class': 'lf-listbox', 'style': 'max-height:220px;overflow:auto;border:1px solid rgba(128,128,128,.35);border-radius:4px;margin-bottom:.8em' },
				list.length ? list.map(function(a) {
					var games = ((presetById(sec.game) || {})[kind] || []).indexOf(a) >= 0;
					return E('div', { 'style': 'display:flex;align-items:center;gap:.5em;padding:3px 8px;font-family:monospace' }, [
						E('span', { 'style': 'flex:1' }, [ a, games ? E('span', { 'class': 'lf-muted', 'style': 'font-family:sans-serif;font-size:90%' }, ' · ' + _('comes with the game')) : '' ]),
						E('button', { 'class': 'cbi-button cbi-button-remove', 'style': 'padding:0 .6em', 'title': _('Remove'),
							'click': ui.createHandlerFn(self, function() { return self.setRule('unlist', [ a ]).then(draw); }) }, '×')
					]);
				}) : E('em', { 'style': 'display:block;padding:8px' }, _('The list is empty.'))));
			body.appendChild(addBox);
			body.appendChild(E('div', { 'style': 'display:flex;flex-wrap:wrap;gap:.5em;margin:.5em 0' }, [
				E('button', { 'class': 'cbi-button cbi-button-add', 'click': ui.createHandlerFn(self, function() {
					var r = parseAddressList(addBox.value);
					return apply(r.list, false).then(function() { if (r.list.length) addBox.value = ''; if (r.ignored) setMsg(msg.textContent + ' ' + nfmt(_('%d entries were not addresses and were skipped.'), r.ignored)); });
				}) }, kind === 'allow' ? _('Add to whitelist') : _('Add to blacklist')),
				E('span', { 'style': 'flex:1' }),
				E('button', { 'class': 'cbi-button', 'click': function() {
					self.download('lobbyfence-' + zone + '-' + (kind === 'allow' ? 'whitelist' : 'blacklist') + '.txt', self.listText(kind));
				} }, _('Download')),
				E('button', { 'class': 'cbi-button', 'click': function() { fileInput.click(); } }, _('Upload…')),
				E('button', { 'class': 'cbi-button', 'click': function() {
					self.copyText(self.listText(kind)).then(function(ok) {
						setMsg(ok ? _('Copied - paste it anywhere to share.') : _('Copying is not allowed by this browser - use Download instead.'), !ok);
					});
				} }, _('Copy'))
			]));
			body.appendChild(E('label', { 'style': 'display:flex;gap:.4em;align-items:center;font-size:90%' }, [
				replace, _('Uploading replaces the list (otherwise it is added to it)')
			]));
			body.appendChild(msg = E('p', { 'style': 'min-height:1.2em;margin:.5em 0' }));
		}

		fileInput.addEventListener('change', function() {
			var f = fileInput.files && fileInput.files[0];
			if (!f) return;
			var rd = new FileReader();
			rd.onload = function() {
				var r = parseAddressList(String(rd.result || ''));
				apply(r.list, replace.checked).then(function() {
					if (r.ignored) setMsg(msg.textContent + ' ' + nfmt(_('%d entries were not addresses and were skipped.'), r.ignored));
				});
				fileInput.value = '';
			};
			rd.readAsText(f);
		});

		draw();
		ui.showModal(_('Whitelist & blacklist - %s').format(zoneShown(sec, zone)), [
			body, fileInput,
			E('p', { 'style': 'font-size:90%;opacity:.8' }, _('Changes take effect on the router immediately.')),
			E('div', { 'class': 'right' }, leaveButton(_('Close'), function() { ui.hideModal(); self.renderRegions(); }))
		]);
	},

	/* --------------------------------------------------- delete zone */

	confirmDeleteZone: function() {
		var self = this, zone = this.zone, sec = zone ? (uci.get('lobbyfence', zone) || {}) : null;
		if (!sec)
			return;
		ui.showModal(_('Delete zone'), [
			E('p', {}, _('Delete "%s"? Its region, its allow / block rules and the servers it learned are removed.').format(zoneShown(sec, zone))),
			E('p', { 'style': 'font-size:90%;opacity:.8' }, _('The change is saved and applied right away, together with any other unsaved changes on this page.')),
			E('div', { 'class': 'right' }, [
				leaveButton(_('Cancel')), ' ',
				E('button', {
					'class': 'cbi-button cbi-button-negative important',
					'click': function() { ui.hideModal(); self.deleteZone(zone); }
				}, _('Delete zone'))
			])
		]);
	},

	deleteZone: function(zone) {
		var next;
		uci.remove('lobbyfence', zone);
		delete this.circles[zone];
		delete this.polygons[zone];
		delete this.dirty[zone];
		window.clearTimeout(this.stageTimer);
		this.saving = false;
		if (this.popup)
			this.popup.remove();
		this.refreshZoneSelect();
		next = uci.sections('lobbyfence', 'zone')[0];
		this.showZone(next ? next['.name'] : null);
		/* Save & Apply, as LuCI's own button does */
		return typeof this.handleSaveApply === 'function' ? this.handleSaveApply(null, '0') : this.handleSave();
	},

	/* ----------------------------------------------------- new zone */

	/* the zone's ports differ from its game preset's (narrowed with Ports seen) */
	portsNarrowed: function(p, zone) {
		var sec = uci.get('lobbyfence', zone || this.zone) || {};
		if (!p || p.custom) return false;
		var list = function(v) { return (Array.isArray(v) ? v : (v ? [ v ] : [])).map(String).sort().join(' '); };
		var q = presetOn(p, sec.platform);
		if (q.either ? list(sec.port) !== list(q.either) : list(sec.remote_port) !== list(q.remote))
			return true;
		if (list(sec.tcp_port) !== list(q.tcp))
			return true;
		/* (a device type on ports of its own: those against the game's for it) */
		return zoneTypes(sec).some(function(t) {
			var tp = typePorts(sec, t);
			return tp.own && !samePorts(tp, presetPorts(p, t));
		});
	},

	/* the preset the zone uses: stored, or recognised from its protocol and ports */
	zonePreset: function(zone) {
		var z = zone || this.zone, sec = uci.get('lobbyfence', z) || {}, p = presetById(sec.game);
		if (p)
			return p;
		var list = function(v) { return (Array.isArray(v) ? v : (v ? [ v ] : [])).map(String).sort().join(' '); };
		var rp = list(sec.remote_port), ep = list(sec.port), proto = sec.proto || 'udp';
		return PRESETS.filter(function(q) {
			return !q.custom && q.proto === proto && (q.either ? ep === list(q.either) && !rp : rp === list(q.remote) && !ep);
		})[0] || presetById('custom');
	},

	/* "Ports seen": the server ports the zone's device used while playing (the
	   router keeps them), to narrow a wide preset (Any game, Apex Legends) to
	   the ports its game really uses - so other games' traffic is left alone */
	/* share: open it on its second page, Share these ports */
	openPortsSeen: function(share) {
		var self = this, zone = this.zone, sec = uci.get('lobbyfence', zone);
		if (!sec)
			return;
		var preset = this.zonePreset(zone), listed = !!preset && !preset.custom && preset.group !== 'any', rows = [], picks = [];
		var introNode = E('p', { 'class': 'lf-ports-intro' });
		var lacksText = E('p', { 'class': 'lf-warn', 'style': 'margin:0 0 .4em' });
		var lacksNode = E('div', { 'class': 'lf-ports-lacks', 'style': 'display:none;margin:.6em 0' }, [ lacksText,
			E('button', { 'class': 'cbi-button lf-ports-known', 'click': function() {
				usePorts(lacks ? null : false, rangesText(tcpPorts.concat(portRanges(preset.tcp))).split(', '));
			} }, _('Use all known ports')) ]);
		var aroundNode = E('p', { 'class': 'lf-warn lf-ports-around', 'role': 'status', 'style': 'display:none;margin:.6em 0' });
		var stateNode = E('p', { 'class': 'lf-ports-state', 'style': 'min-height:1.2em;margin:.5em 0' });
		var listNode = E('div', { 'class': 'lf-servers-list lf-ports-list' }, E('em', {}, _('Reading the ports the router has seen…')));
		var round = E('input', { 'type': 'checkbox', 'class': 'lf-ports-round', 'checked': true, 'change': function() { preview(); } });
		var keep = E('input', { 'type': 'checkbox', 'class': 'lf-ports-keep', 'checked': true, 'change': function() { preview(); } });
		var keepText = E('span', {});
		var keepRow = E('label', { 'class': 'lf-ports-keeprow', 'style': 'display:none;font-size:90%;margin:.4em 0' }, [ keep, ' ', keepText ]);
		var previewNode = E('p', { 'class': 'lf-ports-preview', 'style': 'font-size:90%;margin:.4em 0' });
		var liveNode = E('p', { 'class': 'lf-ports-live', 'style': 'font-size:85%;opacity:.7;margin:.3em 0' });
		var useBtn, clearBtn, busy = false, timer = null, allBox = null, reqN = 0;
		var known = false, failed = '';   /* the router's list is here; or why not */
		/* the ticks the user changed by hand stay as they are when the list refreshes */
		var userSet = {};
		/* device types on ports of their own (a PlayStation in a zone set up for a PC):
		   the router keeps each one's ports apart - pick whose to see and narrow */
		var ztypes = zoneTypes(sec), ownTypes = ztypes.filter(function(t) { return typePorts(sec, t).own; }), groups = [];
		var mainTypes = ztypes.filter(function(t) { return !typePorts(sec, t).own; });
		if (ownTypes.length) {
			groups.push({ main: true, label: (mainTypes.length ? mainTypes : [ sec.platform ]).map(platformName).filter(Boolean).join(' + ') || _('The zone\'s own ports') });
			ownTypes.forEach(function(t) { groups.push({ type: t, label: platformName(t) }); });
		}
		var group = groups[0] || null;
		var groupSel = groups.length ? pageList(E('select', { 'class': 'cbi-input-select lf-ports-type', 'change': function() {
			group = groups[+groupSel.value] || groups[0];
			setGroup();
			rows = []; userSet = {}; known = false; failed = '';
			listNode.innerHTML = '';
			listNode.appendChild(E('em', {}, _('Reading the ports the router has seen…')));
			stateNode.textContent = '';
			load(true);
		} }, groups.map(function(g, i) { return E('option', { 'value': String(i) }, g.label); }))) : null;
		var helpNode = E('p', { 'class': 'lf-ports-help', 'style': 'font-size:90%;opacity:.8' });
		/* the "All" box at the top of the ticks: ticks every port seen, or none */
		function setAll(on) {
			rows.forEach(function(r) { userSet[r.proto + '/' + r.port] = on; });
			picks.forEach(function(c) { c.checked = on; });
			preview();
		}
		/* the zone's own server ports, when they are a narrow set (a game's ports, or ones
		   chosen here before): the ports seen inside them start ticked, so the list shows
		   what the zone filters now. A wide range (Any game, Apex Legends on Xbox) covers
		   nearly every port - then the busy ports are ticked for you instead */
		var zonePorts = [], narrow = false;
		/* nothing to set: the zone has all of the game's known ports (complete), or it goes by the
		   game's port on the device - Call of Duty's 3074 -, whatever port a server uses (byDevice).
		   With only the ports seen so far, the next match's server would not be filtered */
		var complete = false, byDevice = '', game = { list: [] }, lacks = false;
		/* a zone for UDP has a list of its own for TCP: the server ports it filters there as
		   well - for a game that goes on over TCP when its server is blocked over UDP */
		var apart = (sec.proto || 'udp') === 'udp', tcpPorts = portRanges(sec.tcp_port);
		function isApart(r) { return apart && r.proto === 'tcp'; }
		function inZone(r) { return inRanges(r.port, isApart(r) ? tcpPorts : zonePorts); }
		/* a relay's port: a zone that blocks relays checks the servers on every high one, whatever
		   its ports - so none is ticked for you (over TCP: the servers it blocks) */
		function isHigh(r) { return highPorts(sec) && r.port >= (r.proto === 'tcp' ? 20000 : 10000) && !(narrow && inZone(r)); }
		/* the ports of the devices picked (the zone's own, or a type's own) */
		function opt(o) { return group && !group.main ? sec[o + '_' + group.type] : sec[o]; }
		function setGroup() {
			var own = portRanges(opt('port'));
			if (listed)
				game = presetPorts(preset, group && !group.main ? group.type : mainTypes[0] || sec.platform || '');
			zonePorts = portRanges(opt('remote_port'));
			narrow = zonePorts.length > 0 && !own.length && !portRanges(opt('local_port')).length &&
				rangesSize(zonePorts) <= 20000;
			byDevice = own.length && rangesSize(own) <= 1000 ? rangesText(own) : '';
			var all = portRanges(game.list), tcp = apart && listed ? portRanges(preset.tcp) : [], tcpLacks = rangesWithout(tcp, tcpPorts).length > 0;
			lacks = all.length > 0 && rangesSize(all) <= 20000 && !portRanges(opt('local_port')).length &&
				(game.either || !own.length) && rangesWithout(all, game.either ? own : zonePorts).length > 0;
			complete = narrow && !game.either && all.length > 0 && !lacks && !tcpLacks;
			lacksNode.style.display = lacks || tcpLacks ? '' : 'none';
			lacksText.textContent = lacks || tcpLacks ? _('The zone leaves out some of the known ports of %s, so it can miss servers.').format(preset.label) + ' ' +
				[ lacks ? portsText(game) : '', tcp.length ? 'TCP: ' + rangesText(tcp) : '' ].filter(Boolean).join(' · ') : '';
			introNode.textContent = byDevice
				? _('The server ports this zone\'s device used while playing. There is nothing you need to set here: the zone goes by the game\'s port on your device (%s), so it covers everything the game connects to. The ports below change from match to match.').format(byDevice)
				: complete
				? _('The server ports this zone\'s device used while playing. There is nothing you need to set here: the zone already has all known ports of %s. Only if the game uses one that is missing: tick it to add it.').format(preset.label)
				: _('The server ports this zone\'s device used while playing. Tick the game\'s ports and use them for the zone: it then filters only that game, and other games or apps on the device are left alone. The game stays %s.').format(preset && !preset.custom ? preset.label : _('as it is'));
			helpNode.textContent = byDevice
				? _('Packets: what the device sent on the port while LobbyFence watched - it grows while you play.')
				: narrow
				? _('Packets: what the device sent on the port while LobbyFence watched - it grows while you play. Ticked: the ports inside the zone\'s server ports now - untick one to leave it out, tick others to add them. The many short ones are usually the game measuring the ping to its data centres - keep those ticked to keep far data centres blocked there as well.')
				: _('Packets: what the device sent on the port while LobbyFence watched - it grows while you play. Ticked for you: ports with real game traffic (50+ packets in one pass). The many short ones are usually the game measuring the ping to its data centres - tick those too to keep far data centres blocked there as well.');
			if (!peerGame(preset) && !byDevice)
				helpNode.textContent += ' ' + _('Some games also show other players (peers) or relay servers here: tick only the ports of the game\'s servers.');
		}
		setGroup();
		/* the order: a column, highest first (the port number: lowest first) - remembered */
		var SORTS = {
			total: function(a, b) { return b.total - a.total || b.passes - a.passes || a.port - b.port; },
			passes: function(a, b) { return b.passes - a.passes || b.total - a.total || a.port - b.port; },
			servers: function(a, b) { return b.servers - a.servers || b.total - a.total || a.port - b.port; },
			last: function(a, b) { return b.last - a.last || b.total - a.total || a.port - b.port; },
			port: function(a, b) { return a.port - b.port || (a.proto < b.proto ? -1 : a.proto > b.proto ? 1 : 0); }
		};
		var sortBy = store('portsSort');
		if (!SORTS.hasOwnProperty(sortBy))
			sortBy = 'total';
		var sortSel = pageList(E('select', { 'class': 'cbi-input-select lf-ports-sort', 'change': function() { setSort(sortSel.value); } }, [
			E('option', { 'value': 'total' }, _('Packets - most first')),
			E('option', { 'value': 'passes' }, _('Seen in - most passes first')),
			E('option', { 'value': 'servers' }, _('Servers - most first')),
			E('option', { 'value': 'last' }, _('Last seen - newest first')),
			E('option', { 'value': 'port' }, _('Server port - lowest first'))
		]));
		sortSel.value = sortBy;
		function setSort(k) {
			if (!SORTS.hasOwnProperty(k))
				return;
			sortBy = k;
			sortSel.value = k;
			store('portsSort', k);
			render();
			listNode.scrollTop = 0;
		}
		/* a column heading: click to sort by it */
		function head(label, k) {
			if (!k)
				return E('th', {}, label);
			return E('th', { 'class': 'lf-ports-head' + (sortBy === k ? ' lf-on' : ''), 'style': 'cursor:pointer;white-space:nowrap',
				'title': _('Sort by this'), 'click': function() { setSort(k); } },
				label + (sortBy === k ? (k === 'port' ? ' ▲' : ' ▼') : ''));
		}

		/* the block of 100 a port is in - or only the port */
		function block(p, blocks) {
			var lo = Math.floor(p / 100) * 100;
			return blocks ? [ Math.max(lo, 1), Math.min(lo + 99, 65535) ] : [ p, p ];
		}
		/* the ticked ports; and the zone's other ones when they are kept - without those unticked.
		   tcp: the same for the ones it filters over TCP too (the others there always stay) */
		function ranges(tcp) {
			var has = tcp ? tcpPorts : zonePorts, mine = picks.filter(function(c) { return c.lfApart === !!tcp; });
			/* (unticked: only one the zone has - one it does not have starts without a tick) */
			var out = tcp || (narrow && keep.checked) ? rangesWithout(has, mine.filter(function(c) { return !c.checked && inRanges(+c.value, has); })
				.map(function(c) { return block(+c.value, round.checked); })) : [];
			out = out.concat(mine.filter(function(c) { return c.checked && !inRanges(+c.value, out); }).map(function(c) { return block(+c.value, round.checked); }));
			return out.length ? rangesText(out).split(', ') : [];
		}
		/* what the ticks change: { list, tcp } - each null when it stays as it is */
		function changes() {
			var r = ranges(), t = ranges(true), tcp = t.join(', ') === rangesText(tcpPorts) ? null : t;
			return { list: !r.length || (narrow && r.join(', ') === rangesText(zonePorts)) ? null : r, tcp: tcp };
		}
		function preview() {
			var ch = changes(), r = ranges(), n = picks.filter(function(c) { return c.checked; }).length, same = !ch.list && (r.length > 0 || !!ch.tcp);
			var over = ch.tcp || (tcpPorts.length ? rangesText(tcpPorts).split(', ') : null);
			var rest = narrow && picks.length ? rangesText(rangesWithout(zonePorts, picks.filter(function(c) { return !c.lfApart; }).map(function(c) { return block(+c.value, true); }))) : '';
			keepRow.style.display = rest ? 'block' : 'none';
			keepText.textContent = _('Keep the zone\'s other ports too - not seen so far: %s').format(rest);
			if (allBox) {
				allBox.checked = n > 0 && n === picks.length;
				allBox.indeterminate = n > 0 && n < picks.length;
			}
			useBtn.disabled = !ch.list && !ch.tcp;
			previewNode.textContent = (same ? _('The zone\'s server ports stay as they are.') : !r.length ? (byDevice ? '' : _('Tick the ports the game uses.')) : group && !group.main
				? _('The server ports for %s in this zone become: %s').format(group.label, r.join(', '))
				: _('The zone\'s server ports become: %s').format(r.join(', '))) +
				(over ? ' ' + _('Over TCP it also filters: %s').format(over.length ? over.join(', ') : _('none')) : '');
		}
		function render() {
			var top = listNode.scrollTop;
			listNode.innerHTML = '';
			picks = [];
			allBox = null;
			/* a server the zone blocks, still reached on a port it doesn't filter: said, and that
			   port starts with a tick */
			var gets = rows.filter(function(r) { return r.around; });
			aroundNode.style.display = gets.length ? '' : 'none';
			aroundNode.textContent = gets.length ? _('The game still reaches servers this zone blocks, on a port it doesn\'t filter: %s. It is ticked below: press Use these ports, then Save & Apply, to block that too.')
				.format(portNames(gets.map(function(r) { return r.proto + '/' + r.port; }))) : '';
			if (!rows.length) {
				listNode.appendChild(E('p', { 'class': 'lf-ports-empty' }, complete || byDevice
					? _('Nothing seen yet. Play a match with this zone switched on, then open this again.')
					: _('Nothing seen yet. Play a few matches with this zone switched on - its ports must include the game\'s, so start from Any game or a wide preset like Apex Legends - then open this again.')));
				preview();
				return;
			}
			var now = self.routerNow();   /* "last seen" is the router's time: measure it by the router's clock */
			allBox = E('input', { 'type': 'checkbox', 'class': 'lf-ports-all', 'change': function() { setAll(allBox.checked); } });
			listNode.appendChild(E('table', { 'class': 'lf-servers-table' }, [
				E('tr', {}, [
					E('th', {}, E('label', { 'style': 'cursor:pointer;white-space:nowrap', 'title': _('Tick every port - or none') }, [ allBox, ' ', _('All') ])),
					head(_('Server port'), 'port'), head(_('Packets'), 'total'), head(_('Servers'), 'servers'),
					head(_('Seen in'), 'passes'), head(_('Last seen'), 'last') ])
			].concat(rows.slice().sort(SORTS[sortBy]).map(function(r) {
				var key = r.proto + '/' + r.port;
				var c = E('input', { 'type': 'checkbox', 'class': 'lf-ports-pick', 'value': r.port, 'change': function() { userSet[key] = c.checked; preview(); } });
				/* in the zone's ports now - or, for a wide range: busy, real game traffic (short bursts on
				   many ports are the game's data-centre pings; by the most in one pass, as a ping port
				   seen often adds up to a big total too) */
				c.checked = key in userSet ? userSet[key] : r.around ? true : isHigh(r) ? false : isApart(r) ? inZone(r) : narrow ? inRanges(r.port, zonePorts) : !byDevice && r.peak >= 50;
				c.lfApart = isApart(r);
				picks.push(c);
				return E('tr', {}, [
					E('td', {}, c),
					E('td', { 'class': 'lf-mono' }, [ E('label', { 'style': 'cursor:pointer', 'click': function(ev) { if (ev.target.tagName !== 'INPUT') { c.checked = !c.checked; userSet[key] = c.checked; preview(); } } }, key),
						r.around ? E('div', { 'class': 'lf-warn lf-ports-gets', 'style': 'font-family:sans-serif;font-size:85%;white-space:normal' }, _('gets around the zone'))
							: isHigh(r) ? E('div', { 'class': 'lf-ports-high', 'style': 'font-family:sans-serif;font-size:85%;opacity:.8;white-space:normal' }, _('a relay\'s port - checked too')) : '' ]),
					E('td', { 'title': nfmt(_('Most in one pass: %d'), r.peak) }, fmtNum(r.total)), E('td', {}, fmtNum(r.servers)),
					E('td', {}, nfmt(_('%d pass(es)'), r.passes)), E('td', {}, ago(r.last, now))
				]);
			}))));
			listNode.scrollTop = top;
			preview();
		}
		/* read again while the window is open: the router adds what it sees on
		   every learning pass, so the list follows a match as it is played */
		function load(force) {
			if (busy && !force)
				return Promise.resolve();
			busy = true;
			var my = ++reqN;
			return fs.exec('/usr/sbin/lobbyfence', [ 'ports', zone ].concat(group && !group.main ? [ group.type ] : [])).then(function(r) {
				if (my !== reqN)
					return;
				if (!r || r.code !== 0)
					throw new Error(r && (r.stderr || r.stdout) || _('no answer'));
				rows = String(r.stdout || '').split(/\n/).map(function(l) {
					var m = l.match(/^(udp|tcp)\/([0-9]+) ([0-9]+) ([0-9]+) ([0-9]+) ([0-9]+) ([0-9]+) ([01])(?: ([0-9]+)(?: ([0-9]+))?)?$/);
					return m && { proto: m[1], port: +m[2], servers: +m[3], peak: +m[4], first: +m[5], last: +m[6], passes: +m[7],
						total: m[9] != null ? +m[9] : +m[4], around: m[10] ? +m[10] : 0 };
				}).filter(Boolean);
				known = true;
				failed = '';
				whenReleased(listNode, 'ports', render);
				if (sharePage.style.display !== 'none') drawShare();
				liveNode.textContent = _('Updates by itself while this is open - last checked %s.').format(new Date().toLocaleTimeString(pageLocale()));
			}).catch(function(err) {
				if (my !== reqN)
					return;
				if (!rows.length)
					listNode.innerHTML = '';
				failed = errText(err).replace(/^lobbyfence: /, '').trim();
				failed = /no such zone/.test(failed) ? _('Press Save & Apply first - the router does not know this zone yet.')
					: _('Could not read them: %s').format(failed);
				stateNode.textContent = failed;
				if (sharePage.style.display !== 'none') drawShare();
			}).then(function() { if (my === reqN) busy = false; });
		}

		clearBtn = E('button', { 'class': 'cbi-button cbi-button-negative lf-ports-clear', 'click': function() {
			fs.exec('/usr/sbin/lobbyfence', [ 'ports', zone ].concat(group && !group.main ? [ group.type ] : [], [ 'clear' ])).then(function() {
				stateNode.textContent = _('Cleared - the list starts again from the next match.');
				return load();
			}).catch(function(err) { stateNode.textContent = errText(err); });
		} }, _('Clear list'));
		/* server ports for the zone (or the device type picked) - null: all the game's known ports,
		   with the ones the zone has besides; false: they stay. tcp: the ones it filters over TCP
		   too (none given: they stay) */
		function usePorts(list, tcp) {
			var type = group && !group.main ? '_' + group.type : '', either = !list && game.either;
			if (list === null)
				list = either || !rangesWithout(zonePorts, portRanges(game.list)).length ? game.list
					: rangesText(zonePorts.concat(portRanges(game.list))).split(', ');
			if (list) {
				uci.unset('lobbyfence', zone, (either ? 'remote_port' : 'port') + type);
				uci.set('lobbyfence', zone, (either ? 'port' : 'remote_port') + type, list);
			}
			tcp = tcp && tcp.filter(Boolean);
			if (tcp && tcp.length)
				uci.set('lobbyfence', zone, 'tcp_port', tcp);
			else if (tcp)
				uci.unset('lobbyfence', zone, 'tcp_port');
			if (!sec.game && preset && !preset.custom) {
				uci.set('lobbyfence', zone, 'game', preset.id);
				setGameAllow(uci, zone, '', preset);
			}
			ui.hideModal();
			self.stage();
			self.refreshZoneSelect();
			self.updateNotice();
			self.renderStatus();
			self.renderServers();
		}
		useBtn = E('button', { 'class': 'cbi-button cbi-button-positive important lf-ports-use', 'disabled': true, 'click': function() {
			var ch = changes();
			if (ch.list || ch.tcp)
				usePorts(ch.list || false, ch.tcp);
		} }, _('Use these ports'));

		/* Share these ports: the window's second page (the ticks stay as they are). It is what the
		   zone filters on now that goes to LobbyFence's form - saved, applied and played with -
		   not what is only ticked in the list. */
		var shareText = '';
		var shareWhat = E('p', { 'class': 'lf-ports-sharewhat', 'style': 'font-weight:bold;margin:.4em 0' });
		var shareWarn = E('div', { 'class': 'lf-ports-sharewarn lf-bad', 'role': 'status', 'style': 'margin:.5em 0' }), shareSaid = '';
		var shareDone = E('p', { 'class': 'lf-ports-sharedone', 'role': 'status', 'style': 'min-height:1.2em;margin:.5em 0' });
		var shareGame = E('input', { 'type': 'text', 'class': 'cbi-input-text lf-ports-sharegame', 'maxlength': 60, 'style': 'width:100%;max-width:320px',
			'placeholder': _('The game\'s name'), 'input': function() { drawShare(); } });
		var shareType = pageList(E('select', { 'class': 'cbi-input-select lf-ports-sharetype', 'change': function() { drawShare(); } },
			[ E('option', { 'value': '' }, '–') ].concat(PLATFORMS.map(function(p) { return E('option', { 'value': p[0] }, p[1]); }),
				[ E('option', { 'value': 'mobile' }, _('Mobile')) ])));
		var shareTested = E('input', { 'type': 'checkbox', 'class': 'lf-ports-sharetested', 'change': function() { drawShare(); } });
		var shareBox = E('textarea', { 'class': 'cbi-input-textarea lf-ports-sharetext', 'rows': 6, 'readonly': 'readonly', 'spellcheck': 'false' });
		var shareGameRow = E('label', { 'style': 'display:block;margin:.4em 0' }, [ _('Game') + ': ', shareGame ]);
		var shareTypeRow = E('label', { 'style': 'display:block;margin:.4em 0' }, [ _('Device type') + ': ', shareType ]);
		var shareForm = E('div', {}, [
			shareGameRow, shareTypeRow,
			E('label', { 'style': 'display:block;margin:.6em 0;cursor:pointer' }, [ shareTested, ' ',
				_('I tested exactly these ports in at least 10 full matches: the filter worked in all of them, and only the game\'s servers showed up - no other players, no relays.') ]),
			E('p', { 'style': 'margin:.6em 0 .3em' }, _('This is all that is sent - no names, no addresses:')),
			shareBox,
			E('p', { 'style': 'font-size:90%;opacity:.8;margin:.4em 0' }, _('Anonymous: no account needed, and only LobbyFence\'s maintainer sees it.'))
		]);
		var shareGo = E('button', { 'class': 'cbi-button cbi-button-positive important lf-ports-sharego', 'disabled': true, 'click': function() {
			/* (copied as well, in case the form opens empty) */
			self.copyText(shareText).then(function(ok) {
				shareDone.textContent = _('The form opened in a new tab, already filled in: press Submit there. Thank you!') +
					(ok ? ' ' + _('If its box is empty, paste the text: it is copied.') : '');
			});
			self.openWindow(PORTS_URL + '?usp=pp_url&' + PORTS_TESTED + '=' + encodeURIComponent(PORTS_TESTED_YES) +
				'&' + PORTS_TEXT + '=' + encodeURIComponent(shareText));
		} }, _('Open the form'));
		/* the kinds of device the ports are for: the devices picked above, a phone's game, the
		   zone's own - or the one chosen here (a zone set to Any game does not know) */
		function shareKnown() {
			if (group && !group.main)
				return [ group.type ];
			if (listed && preset.group === 'mobile')
				return [ 'mobile' ];
			var t = ztypes.filter(function(x) { return !typePorts(sec, x).own; });
			return t.length ? t : [ sec.platform ].filter(Boolean);
		}
		/* what looks wrong with these ports. Only warnings: that nothing shows here does not
		   mean that all is well - a relay in a data centre looks just like a game server */
		function shareDoubts(mins, map) {
			var used = rows.filter(inZone), out = [];
			var relays = used.filter(function(r) { return inRanges(r.port, RELAY_PORTS); }).map(function(r) { return r.proto + '/' + r.port; });
			var size = rangesSize(zonePorts), near = rangesSize(used.map(function(r) { var lo = r.port - r.port % 100; return [ lo, lo + 99 ]; }));
			if (mins < PORTS_ENOUGH)
				out.push(nfmt(_('The router has watched only about %d min of play on these ports so far. Play more matches before you send them.'), mins));
			if (relays.length)
				out.push(_('Used by relays and for direct connections between players, usually not by game servers: %s. Leave that out and test again.').format(relays.join(', ')));
			if (map.relays)
				out.push(nfmt(_('Steam relay servers on the map: %d. They only pass the traffic on, so the game\'s real server can be somewhere else.'), map.relays));
			if (map.other >= 5 && map.otherPlaces >= .8 * map.other)
				out.push(nfmt(_('%d addresses in %d different towns are not in a data centre LobbyFence knows. Check on the map that they are not other players.'), map.other, map.otherPlaces));
			if (size > 1000 && size > 3 * near)
				out.push(nfmt(_('The zone has %d server ports, but only %d of them were used so far. Leave out the ones the game does not need.'), size, used.length));
			return out;
		}
		function drawShare() {
			var types = shareKnown(), need = !types.length;
			if (need && shareType.value)
				types = [ shareType.value ];
			var game = listed ? String(preset.en || preset.label) : oneLine(shareGame.value);
			var mins = playedMinutes(rows.filter(inZone), zonePorts.concat(tcpPorts), +(self.status && self.status.interval) || 20);
			var ours = types.length > 0 && listed && types.every(function(t) {
				var z = typePorts(sec, t), p = presetPorts(preset, t);
				return z.either === p.either && rangesText(portRanges(z.list)) === rangesText(portRanges(p.list));
			}) && rangesText(tcpPorts) === rangesText(portRanges(preset.tcp));
			var map = seenOnMap(self.servers || []);
			var stop = listed && peerGame(preset) ? _('This game is played peer-to-peer: its ports show the other players, not game servers. There is nothing to share.')
				: ours ? _('LobbyFence already comes with these ports for this game: nothing to share.')
				: self.unapplied() ? _('Save & Apply your changes first, then test these ports.')
				: !narrow ? _('This zone still filters a wide range of ports. Narrow it to the game\'s own ports first, and test those.')
				: known ? (mins < 1 ? _('No match seen on these ports yet: play with them first.') : '')
				: failed || _('Reading the ports the router has seen…');
			shareWhat.textContent = [ listed ? preset.label : shareGame.value.trim(), types.map(function(t) { return t === 'mobile' ? _('Mobile') : platformName(t); }).join(' + '),
				narrow ? portsText({ list: [ rangesText(zonePorts) ] }) : '', narrow && apart && tcpPorts.length ? 'TCP: ' + rangesText(tcpPorts) : '' ].filter(Boolean).join(' · ');
			var said = stop ? [ stop ] : shareDoubts(mins, map);
			if (shareSaid !== said.join('\n')) {
				shareSaid = said.join('\n');
				shareWarn.innerHTML = '';
				said.forEach(function(t) { shareWarn.appendChild(E('p', { 'style': 'margin:.4em 0' }, t)); });
			}
			shareWarn.style.display = said.length ? '' : 'none';
			shareWarn.classList.toggle('lf-bad', stop !== _('Reading the ports the router has seen…'));
			shareForm.style.display = stop ? 'none' : '';
			shareGameRow.style.display = listed ? 'none' : 'block';
			shareTypeRow.style.display = need ? 'block' : 'none';
			shareText = stop ? '' : portsShareText({ game: game, types: types, proto: sec.proto, ranges: zonePorts, tcp: apart ? tcpPorts : null, rows: rows, minutes: mins, map: map, tested: shareTested.checked,
				version: 'LobbyFence ' + (self.status && self.status.version || '?') + (testBuild(self.status) ? ' ' + testBuild(self.status) : '') });
			if (shareBox.value !== shareText)
				shareBox.value = shareText;
			shareGo.disabled = !!stop || !game || !types.length || !shareTested.checked;
		}
		function openShare(on) {
			mainPage.style.display = on ? 'none' : '';
			sharePage.style.display = on ? '' : 'none';
			if (on) {
				shareDone.textContent = '';
				drawShare();
			}
			var box = mainPage.closest('.modal');
			if (box) {
				box.scrollTop = 0;
				if (box.parentNode) box.parentNode.scrollTop = 0;
			}
		}
		var sharePage = E('div', { 'class': 'lf-ports-share', 'style': 'display:none' }, [
			E('div', { 'class': 'lf-testfirst' }, [
				E('strong', {}, _('Test them well before you share them.')), ' ',
				_('Ports that work can still be wrong: some games also show other players (peers), or relay servers that only pass the traffic on. Only the game\'s servers count - wrong ports would break the filter for everyone who picks this game.'),
				E('ol', {}, [
					E('li', {}, _('Tick as few ports as possible, and nothing from other apps (voice chat, downloads). Press Use these ports, then Save & Apply.')),
					E('li', {}, _('Take your time: play at least 10 full matches, in different modes and on different days.')),
					E('li', {}, [ _('Look at the map in every match: only the game\'s servers may show up.'),
						E('ul', {}, [
							E('li', {}, _('Many single dots in different small towns are probably other players.')),
							E('li', {}, _('A server that is near while the game shows a high ping is probably a relay.'))
						]) ]),
					E('li', {}, _('If you see either, leave out more ports and test again. If that does not help, do not share them.'))
				])
			]),
			shareWhat, shareWarn, shareForm, shareDone,
			E('div', { 'class': 'right' }, [
				E('button', { 'class': 'cbi-button lf-ports-shareback', 'click': function() { openShare(false); } }, _('Back')), ' ',
				shareGo
			])
		]);

		var mainPage = E('div', {}, [
			introNode,
			aroundNode,
			lacksNode,
			groupSel ? E('label', { 'class': 'lf-ports-typerow', 'style': 'display:block;margin:.4em 0' }, [ _('Devices') + ': ', groupSel,
				E('div', { 'style': 'font-size:90%;opacity:.8;margin-top:.2em' }, _('Each device type with ports of its own has a list of its own: pick whose ports to see and use.')) ]) : '',
			E('label', { 'class': 'lf-ports-sortrow', 'style': 'display:block;font-size:90%;margin:.4em 0' }, [ _('Sort by') + ' ', sortSel,
				E('span', { 'style': 'opacity:.7' }, ' ' + _('(or click a column)')) ]),
			listNode,
			E('label', { 'style': 'display:block;font-size:90%;margin:.4em 0' }, [ round, ' ', _('Round to blocks of 100 ports (the game\'s next servers often use a nearby port)') ]),
			keepRow,
			previewNode,
			liveNode,
			helpNode,
			stateNode,
			E('div', { 'class': 'right' }, [
				leaveButton(_('Cancel')), ' ',
				clearBtn, ' ',
				E('button', { 'class': 'cbi-button lf-ports-shareopen', 'title': _('Send this game\'s ports to LobbyFence, so everyone gets them in the next version'),
					'click': function() { openShare(true); } }, _('Share these ports…')), ' ',
				useBtn
			])
		]);
		ui.showModal(_('Ports seen - %s').format(zoneShown(sec, zone)), [ mainPage, sharePage ]);
		if (share)
			openShare(true);
		load();
		/* every 5 s until the window closes (Cancel, Use these ports, or another window),
		   not while the browser tab is in the background. On ASUS every 10 s: each
		   refresh there is a request through the router's add-on settings file (a
		   write to its flash, two lines in its system log) - and the ports seen
		   change once per learning pass anyway (every 20 s) */
		timer = window.setInterval(function() {
			if (!document.body.contains(listNode)) {
				window.clearInterval(timer);
				return;
			}
			if (!document.hidden)
				load();
		}, MERLIN ? 10000 : 5000);
	},

	/* switch a zone to another game: its ports, protocol and the game's recommended
	   settings - the device and the region stay; the learned servers are kept by
	   the router under the old game (Servers file) and the zone learns anew */
	openChangeGame: function() {
		var self = this, zone = this.zone, sec = uci.get('lobbyfence', zone);
		if (!sec)
			return;
		var old = this.zonePreset(zone), preset = old;
		var game = gameSelect('lf-cg-game');
		var info = E('div', { 'class': 'lf-cg-info', 'style': 'font-size:90%;opacity:.8;margin-top:.3em' });
		/* the device type (PC & console games): one for each device, and a ports
		   field for each type in use - a game may use other ports on each */
		var zdevs = zoneDevices(sec), multi = zdevs.length > 1, oldPorts = {};
		/* (each type's ports now, before anything changes: while the game stays the
		   same, a type's field starts with them) */
		zoneTypes(sec).forEach(function(t) { oldPorts[t] = zoneTypePorts(sec, old, t); });
		var typeSels = (multi ? zdevs : [ zdevs[0] || { type: sec.platform || '' } ]).map(function() { return platformSelect('lf-cg-platform'); });
		var platform = typeSels[0];
		var platformRow = E('div', { 'style': 'margin:.6em 0' }, [ E('label', { 'style': 'display:block;font-weight:bold;margin-bottom:.2em' }, multi ? _('Device types') : _('Device type')) ]
			.concat(multi ? zdevs.map(function(d, i) {
				return E('div', { 'class': 'lf-devrow lf-cg-devrow' }, [
					E('span', { 'class': 'lf-devname' }, self.deviceLabel(d.dev)),
					typeSels[i]
				]);
			}) : [ platform ])
			.concat([ E('div', { 'class': 'lf-cg-platinfo', 'style': 'font-size:90%;opacity:.8;margin-top:.3em' }) ]));
		var portsBox = E('div', { 'class': 'lf-cg-portsbox' }), fields = {}, gameChanged = false;
		var proto = protoSelect('lf-cg-proto');
		var burst = E('input', { 'class': 'cbi-input-text lf-cg-burst', 'type': 'number', 'min': 0, 'max': 10000, 'style': 'width:6em' });
		var hint = E('div', { 'style': 'font-size:90%;opacity:.8;margin-top:.3em' });
		var rename = E('input', { 'type': 'checkbox', 'class': 'lf-cg-rename' });
		var renameRow = E('label', { 'style': 'display:flex;gap:.5em;align-items:center;margin:.6em 0' }, [ rename, E('span') ]);
		var error = E('p', { 'class': 'lf-bad', 'style': 'min-height:1.2em;margin:.5em 0 0' });
		var keepNote = E('p', { 'class': 'lf-cg-keep', 'style': 'font-size:90%;margin:.6em 0;display:none' });
		var label = sec.label || zone, shown = zoneShown(sec, zone);
		var oldGame = /^[a-z0-9_]+$/.test(sec.game || '') ? sec.game : 'other';
		var oldName = (presetById(oldGame) || {}).label || (oldGame === 'other' ? _('no game') : oldGame);

		function row(l, fields) {
			return E('div', { 'style': 'margin:.6em 0' }, [ E('label', { 'style': 'display:block;font-weight:bold;margin-bottom:.2em' }, l) ].concat(fields));
		}
		/* the device types picked, each once, in the devices' order ('' while none is,
		   or for a game that is the same on every device) */
		function typesNow(base) {
			var out = [];
			if (needsPlatform(base))
				typeSels.forEach(function(x) { if (x.value && out.indexOf(x.value) < 0) out.push(x.value); });
			return out.length ? out : [ '' ];
		}
		/* what a type's field starts with: the zone's ports for it while the game is
		   the one it had, else the game's ports on that type */
		function startPorts(base, t) {
			if (!gameChanged && t && oldPorts[t])
				return oldPorts[t];
			if (!gameChanged && (!t || !base.platforms))
				return typePorts(sec, '');
			return presetPorts(base, t);
		}
		/* a ports field for each type in use (one for all when the game uses the same
		   ports on every device type): what is typed in a field stays while its type does */
		function portFields() {
			var base = presetById(game.value) || old, types = base.platforms ? typesNow(base) : [ '' ], next = {};
			/* (one field for several device types: it says whose ports these are) */
			var shared = base.platforms ? [] : typesNow(base).filter(Boolean);
			portsBox.innerHTML = '';
			types.forEach(function(t) {
				var f = fields[t];
				if (!f) {
					var w = startPorts(base, t);
					f = { either: w.either, area: portsArea('lf-cg-ports') };
					f.area.value = w.list.join(' ');
					f.area.setAttribute('data-type', t);
				}
				f.area.placeholder = base.custom ? _('e.g. 3074 or 30000-45000') : '';
				next[t] = f;
				portsBox.appendChild(E('div', { 'class': 'lf-cg-portsrow', 'style': 'margin:.6em 0' }, [
					E('label', { 'style': 'display:block;font-weight:bold;margin-bottom:.2em' },
						(f.either ? _('Game ports (either side)') : _('Game server ports')) +
							(types.length > 1 ? ' · ' + platformName(t) : shared.length > 1 ? ' · ' + shared.map(platformName).join(' + ') : '')),
					f.area
				]));
			});
			fields = next;
			types.forEach(function(t) { fields[t].area.lfGrow(); });
			/* what the game uses on each of them */
			info.innerHTML = '';
			(base.platforms && types.length > 1 ? types : [ types[0] ]).forEach(function(t) {
				info.appendChild(E('div', {}, (base.platforms && types.length > 1 ? platformName(t) + ': ' : '') +
					presetSummary(needsPlatform(base) ? presetOn(base, t) : base)));
			});
		}
		/* fill in what the chosen game uses; the zone's own values while it is the same game */
		function fill(first) {
			var base = presetById(game.value) || old;
			platformRow.style.display = needsPlatform(base) ? '' : 'none';
			platformRow.lastChild.textContent = !needsPlatform(base) ? '' : (base.platforms
				? (multi ? _('%s uses other ports on each device type: each device is filtered on its own type\'s ports, below.') : _('%s uses other ports on each device type.')).format(base.name || base.label)
				: _('Same ports on every device type.'));
			preset = needsPlatform(base) ? presetOn(base, platform.value) : base;
			if (first) {
				proto.value = sec.proto || preset.proto;
				var bs = sec.burst_servers;
				burst.value = (bs == null || bs === '') ? '0' : String(bs);
			}
			else {
				proto.value = preset.proto;
				burst.value = String(preset.burst || 0);
				fields = {};
			}
			portFields();
			hint.textContent = burstAdvice(preset.burst != null ? preset : null);
			var newName = preset.custom ? '' : (preset.name != null ? preset.name : preset.label);
			var wasDefault = !old.custom && [ old.label, old.name, old.en, old.enName ].concat(old.aka || []).indexOf(label) >= 0;
			renameRow.style.display = newName && newName !== label && newName !== shown ? '' : 'none';
			renameRow.lastChild.textContent = _('Rename the zone to "%s"').format(newName);
			rename.checked = wasDefault;
			rename.dataset.name = newName;
			var other = preset.id !== oldGame;
			keepNote.style.display = other ? '' : 'none';
			keepNote.textContent = other ? _('The servers this zone learned for %s stay saved under %s, with their locations (see Servers file) - nothing is looked up again. The zone then learns %s\'s servers from scratch, so the two games\' servers are never mixed.')
				.format(oldName, oldName, preset.label) : '';
		}
		game.value = old.id;
		typeSels.forEach(function(x, i) {
			var t = multi ? zdevs[i].type : (zdevs[0] ? zdevs[0].type : sec.platform);
			x.value = platformName(t) ? t : '';
			/* another type: its own ports field (the others keep what they hold) */
			x.addEventListener('change', function() {
				var base = presetById(game.value) || old;
				preset = needsPlatform(base) ? presetOn(base, platform.value) : base;
				portFields();
			});
		});
		game.addEventListener('change', function() { gameChanged = true; fill(false); });
		fill(true);

		ui.showModal(_('Change game – %s').format(shown), [
			E('p', {}, multi ? _('Pick another game to use its ports and recommended settings. The devices and the region you drew stay as they are.')
				: _('Pick another game to use its ports and recommended settings. The device and the region you drew stay as they are.')),
			row(_('Game'), [ game, info ]),
			platformRow,
			keepNote,
			portsBox,
			row(_('Protocol'), [ proto ]),
			row(_('Open for server tests'), [
				E('div', { 'style': 'display:flex;gap:.5em;align-items:center;flex-wrap:wrap' }, [ _('more than'), burst, _('servers at once (0 = off)') ]),
				hint
			]),
			renameRow,
			error,
			E('div', { 'class': 'right' }, [
				leaveButton(_('Cancel')), ' ',
				E('button', {
					'class': 'cbi-button cbi-button-positive important lf-cg-apply',
					'click': function() {
						var bn = parseInt(burst.value || '0', 10);
						var base = presetById(game.value) || old, typed = needsPlatform(base);
						if (typed && typeSels.some(function(x) { return !x.value; }))
							return (error.textContent = (multi ? _('Choose each device\'s type - %s.') : _('Choose the device type - %s.')).format(_('PC or a console')));
						/* each type's ports, as its field has them */
						var tports = {}, bad = null, shown = Object.keys(fields);
						shown.forEach(function(t) {
							var list = parsePorts(fields[t].area.value), who = shown.length > 1 ? platformName(t) + ': ' : '';
							if (list === null)
								bad = bad || who + _('Ports must be numbers (1-65535) or ranges like 30000-45000.');
							else if (!list.length)
								bad = bad || who + _('Enter the game\'s ports.');
							tports[t] = { either: fields[t].either, list: list || [] };
						});
						if (bad)
							return (error.textContent = bad);
						if (!isFinite(bn) || bn < 0 || bn > 10000)
							return (error.textContent = _('Open for server tests: 0-10000 servers.'));
						var devs = zdevs.map(function(d, i) { return { dev: d.dev, type: typed ? typeSels[multi ? i : 0].value : '' }; });
						/* (one field for all: a game with the same ports on every device type) */
						var main = tports[typed && devs.length ? devs[0].type : shown[0]] || tports[shown[0]];
						devs.forEach(function(d) { if (d.type && !tports[d.type]) tports[d.type] = main; });
						uci.set('lobbyfence', zone, 'proto', proto.value);
						uci.set('lobbyfence', zone, main.either ? 'port' : 'remote_port', main.list);
						uci.unset('lobbyfence', zone, main.either ? 'remote_port' : 'port');
						setGameAllow(uci, zone, sec.game, preset);
						uci.set('lobbyfence', zone, 'game', preset.id);
						if (devs.length)
							setZoneDevices(uci, zone, devs, tports, typed);
						else if (typed)
							uci.set('lobbyfence', zone, 'platform', platform.value);
						else
							uci.unset('lobbyfence', zone, 'platform');
						uci.set('lobbyfence', zone, 'burst_servers', String(bn));
						if (!sec.burst_open)
							uci.set('lobbyfence', zone, 'burst_open', '20');
						if (rename.checked && rename.dataset.name && renameRow.style.display !== 'none')
							uci.set('lobbyfence', zone, 'label', rename.dataset.name);
						ui.hideModal();
						self.stage();
						self.refreshZoneSelect();
						self.updateNotice();
						self.renderStatus();
						self.renderServers();
					}
				}, _('Change'))
			])
		], 'lf-modal-wide');
		Object.keys(fields).forEach(function(t) { fields[t].area.lfGrow(); });
	},

	/* names for the zone's devices: LuCI's host hints, once - the router's own
	   list comes when a window needs it (Devices…, New zone): on Asuswrt-Merlin
	   every request pauses ASUS's WAN watchdog, so just watching the map sends none */
	knownDevices: function() {
		var self = this;
		if (!this.devList && !this.devLoading) {
			this.devLoading = loadDevices(true).then(function(list) {
				if (!self.devList) {
					self.devList = list || [];
					self.renderStatus();
				}
			}, function() { if (!self.devList) self.devList = []; });
		}
		return this.devList || [];
	},

	/* a zone device in the list of devices the page knows (null when it is not there) */
	deviceEntry: function(dev) {
		var mac = isMac(dev) ? String(dev).trim().toLowerCase().replace(/-/g, ':') : null;
		return this.knownDevices().filter(function(x) {
			return mac ? x.mac === mac : (x.ipv4.indexOf(dev) >= 0 || x.ipv6.indexOf(dev) >= 0);
		})[0] || null;
	},

	/* its name ('' when it has none) - kept in this browser, for when the page does not have the
	   list: outside LuCI it comes only when a window needs it */
	deviceName: function(dev) {
		var d = this.deviceEntry(dev), names = store('names') || {}, key = String(dev).trim().toLowerCase();
		if (d && d.name && names[key] !== d.name) {
			names[key] = d.name;
			store('names', names);
		}
		return names[key] || '';
	},

	/* a zone device for a window's rows: "<name> (<address>)" - a device without
	   a name given by its MAC address: its IPv4 address, to tell which it is */
	deviceLabel: function(dev) {
		var d = this.deviceEntry(dev), n = d ? (d.name || (isMac(dev) ? d.ipv4[0] : '')) : '';
		return n ? n + ' (' + dev + ')' : dev;
	},

	/* "Devices…": the zone's devices - add one, take one out, and (PC & console
	   games) say which type each is: each type's devices are filtered on the
	   game's ports for that type, so a PC and a PlayStation can share a zone.
	   Each device's ports are shown under it. */
	openDevices: function() {
		var self = this, zone = this.zone, sec = uci.get('lobbyfence', zone);
		if (!sec)
			return;
		var preset = this.zonePreset(zone), typed = needsPlatform(preset), perType = typed && !!preset.platforms;
		var rows = zoneDevices(sec).map(function(d) { return { dev: d.dev, type: d.type }; });
		var listNode = E('div', { 'class': 'lf-devs-list' });
		var allPorts = E('div', { 'class': 'lf-devports lf-devs-allports' });
		var error = E('p', { 'class': 'lf-bad', 'style': 'min-height:1.2em;margin:.5em 0 0' });
		var devicePick = pageList(E('select', { 'class': 'cbi-input-select lf-devs-pick', 'style': 'width:100%;display:none' }));
		var manual = E('input', { 'class': 'cbi-input-text lf-devs-manual', 'placeholder': _('192.168.1.50 or aa:bb:cc:dd:ee:ff'), 'style': 'width:100%' });
		var addType = typed ? platformSelect('lf-devs-addtype') : null;
		var known = [];

		/* the ports a type's devices are (or, once saved, will be) filtered on */
		function portsOf(t) {
			return zoneTypePorts(sec, preset, t, rows.length ? rows[0].type : '');
		}
		function inZone(dev) {
			dev = String(dev).toLowerCase();
			return rows.some(function(r) { return r.dev.toLowerCase() === dev; });
		}
		/* a device on the network that is in the zone - by its MAC address or by
		   one of its IP addresses */
		function knownInZone(d) {
			return inZone(d.mac) || d.ipv4.concat(d.ipv6).some(inZone);
		}
		/* the devices on the network that are not in the zone yet */
		function fillPick() {
			var keep = devicePick.value;
			devicePick.innerHTML = '';
			if (!known.length)
				return;
			devicePick.appendChild(E('option', { 'value': '', 'disabled': 'disabled', 'hidden': 'hidden' }, _('Choose a device…')));
			known.forEach(function(d) {
				if (!knownInZone(d))
					devicePick.appendChild(E('option', { 'value': d.mac }, deviceLabel(d)));
			});
			devicePick.appendChild(E('option', { 'value': DEVICE_MANUAL }, _('Enter an address manually…')));
			devicePick.value = keep;
			if (devicePick.selectedIndex < 0)
				devicePick.selectedIndex = 0;
			devicePick.style.display = '';
		}
		function syncManual() {
			manual.style.display = (!devicePick.options.length || devicePick.value === DEVICE_MANUAL) ? '' : 'none';
		}
		function render() {
			listNode.innerHTML = '';
			if (!rows.length)
				listNode.appendChild(E('p', { 'class': 'lf-muted' }, _('No device yet - add the one the game runs on.')));
			rows.forEach(function(r, i) {
				var sel = null, portsNode = perType ? E('div', { 'class': 'lf-devports lf-devs-ports' }) : null;
				function showPorts() {
					if (portsNode)
						portsNode.textContent = r.type ? portsText(portsOf(r.type)) : _('Choose its type to see its ports.');
				}
				if (typed) {
					sel = platformSelect('lf-devs-type');
					sel.value = r.type;
					/* (the first device's type decides which type the zone's own ports are for:
					   every row again) */
					sel.addEventListener('change', function() {
						r.type = sel.value;
						render();
						var again = listNode.querySelectorAll('.lf-devs-type')[i];
						if (again)
							again.focus();
					});
				}
				listNode.appendChild(E('div', { 'class': 'lf-devs-item' }, [
					E('div', { 'class': 'lf-devrow lf-devs-row' }, [
						E('span', { 'class': 'lf-devname lf-devs-name' }, self.deviceLabel(r.dev)),
						sel || '',
						E('button', { 'class': 'cbi-button lf-devs-remove', 'title': _('Take this device out of the zone'),
							'click': function() { rows.splice(i, 1); render(); } }, _('Remove'))
					]),
					portsNode || ''
				]));
				showPorts();
			});
			allPorts.textContent = perType || !rows.length ? '' :
				(typed ? _('Every device type uses the same ports here.') + ' ' : '') + portsText(portsOf(typed ? rows[0].type : ''));
			fillPick();
			syncManual();
		}
		function addDevice() {
			var dev = (devicePick.options.length && devicePick.value !== DEVICE_MANUAL) ? devicePick.value : manual.value.trim();
			if (isMac(dev))
				dev = dev.toLowerCase().replace(/-/g, ':');
			if (!validDevice(dev))
				return (error.textContent = _('Pick a device, or enter a valid IPv4/IPv6 or MAC address.'));
			/* (also under another of its addresses: a device is filtered once, on one type's ports) */
			if (inZone(dev) || known.some(function(d) {
				return (d.mac === dev || d.ipv4.indexOf(dev) >= 0 || d.ipv6.indexOf(dev) >= 0) && knownInZone(d);
			}))
				return (error.textContent = _('That device is in this zone already.'));
			if (typed && !addType.value)
				return (error.textContent = _('Choose the device type - %s.').format(_('PC or a console')));
			rows.push({ dev: dev, type: typed ? addType.value : '' });
			error.textContent = '';
			manual.value = '';
			devicePick.value = '';
			if (addType)
				addType.value = '';
			render();
		}
		devicePick.addEventListener('change', syncManual);

		loadDevices().then(function(list) {
			if (!list.length)
				return;
			self.devList = known = list;
			render();
		});
		render();

		ui.showModal(_('Devices – %s').format(zoneShown(sec, zone)), [
			E('p', {}, typed
				? (preset.platforms
					? _('The devices this zone filters, and what each one is: %s uses other ports on each device type, so each device is filtered on its own type\'s ports.').format(preset.name || preset.label)
					: _('The devices this zone filters, and what each one is (%s uses the same ports on every device type).').format(preset.name || preset.label))
				: _('The devices this zone filters.')),
			listNode,
			allPorts,
			E('div', { 'style': 'margin:.9em 0 .1em;font-weight:bold' }, _('Add a device')),
			E('div', { 'class': 'lf-devrow lf-devs-addrow', 'style': 'align-items:flex-start' }, [
				E('div', { 'style': 'flex:1 1 14em;min-width:0' }, [ devicePick, manual ]),
				addType || '',
				E('button', { 'class': 'cbi-button cbi-button-add lf-devs-add', 'click': addDevice }, _('Add'))
			]),
			error,
			E('div', { 'class': 'right' }, [
				leaveButton(_('Cancel')), ' ',
				E('button', {
					'class': 'cbi-button cbi-button-positive important lf-devs-save',
					'click': function() {
						if (!rows.length)
							return (error.textContent = _('A zone needs a device. To stop filtering, switch the zone off or delete it.'));
						if (typed && rows.some(function(r) { return !r.type; }))
							return (error.textContent = _('Choose each device\'s type - %s.').format(_('PC or a console')));
						/* each type's ports: as shown under its devices */
						var ports = {};
						rows.forEach(function(r) { if (r.type && !ports[r.type]) ports[r.type] = portsOf(r.type); });
						setZoneDevices(uci, zone, rows, ports, typed);
						ui.hideModal();
						self.stage();
						self.refreshZoneSelect();
						self.updateNotice();
						self.renderStatus();
					}
				}, _('Save'))
			])
		], 'lf-modal-wide');
	},

	openNewZone: function() {
		var self = this, preset = presetById(DEFAULT_PRESET), nameTouched = false, portsTouched = false;

		var game = gameSelect();
		var gameInfo = E('div', { 'style': 'font-size:90%;opacity:.8;margin-top:.3em' });
		var platform = platformSelect('lf-nz-platform');
		var platformInfo = E('div', { 'style': 'font-size:90%;opacity:.8;margin-top:.3em' });
		var platformRow = E('div', { 'style': 'margin:.6em 0' }, [ E('label', { 'style': 'display:block;font-weight:bold;margin-bottom:.2em' }, _('Device type')), platform, platformInfo ]);
		var name = E('input', { 'class': 'cbi-input-text', 'placeholder': _('e.g. My shooter'), 'style': 'width:100%',
			'input': function() { nameTouched = !!this.value; } });
		var devicePick = pageList(E('select', { 'class': 'cbi-input-select', 'style': 'width:100%;display:none' }));
		var device = E('input', { 'class': 'cbi-input-text', 'placeholder': _('192.168.1.50 or aa:bb:cc:dd:ee:ff'), 'style': 'width:100%' });
		var deviceInfo = E('div', { 'style': 'font-size:90%;opacity:.8;margin-top:.3em' });
		var proto = protoSelect();
		var ports = E('input', { 'class': 'cbi-input-text', 'style': 'width:100%',
			'input': function() { portsTouched = true; } });
		var portsLabel = E('label', { 'style': 'display:block;font-weight:bold;margin-bottom:.2em' }, _('Game ports'));
		var modeTouched = false;
		var modeSel = pageList(E('select', { 'class': 'cbi-input-select', 'style': 'width:100%', 'change': function() { modeTouched = true; } }, [
			E('option', { 'value': 'strict' }, _('Strict - block everything outside the region and anything not located yet')),
			E('option', { 'value': 'enforce' }, _('Enforce - block servers located outside the region')),
			E('option', { 'value': 'monitor' }, _('Monitor - only learn and show, block nothing'))
		]));
		var burst = E('input', { 'class': 'cbi-input-text', 'type': 'number', 'min': 0, 'max': 10000, 'style': 'width:6em',
			'input': function() { burstTouched = true; } });
		var burstOpen = E('input', { 'class': 'cbi-input-text', 'type': 'number', 'min': 1, 'max': 3600, 'value': 20, 'style': 'width:6em' });
		var burstTouched = false;
		var burstHint = E('div', { 'style': 'font-size:90%;opacity:.8;margin-top:.3em' });
		var error = E('p', { 'class': 'lf-bad', 'style': 'min-height:1.2em;margin:.5em 0 0' });

		function row(label, fields) {
			return E('div', { 'style': 'margin:.6em 0' }, [
				typeof label === 'string' ? E('label', { 'style': 'display:block;font-weight:bold;margin-bottom:.2em' }, label) : label
			].concat(fields));
		}

		function applyPreset() {
			var base = presetById(game.value) || presetById(DEFAULT_PRESET);
			platformRow.style.display = needsPlatform(base) ? '' : 'none';
			platformInfo.textContent = !needsPlatform(base) ? '' : (base.platforms
				? _('%s uses other ports on each device type.').format(base.name || base.label)
				: _('Same ports on every device type.'));
			preset = needsPlatform(base) ? presetOn(base, platform.value) : base;
			proto.value = preset.proto;
			if (!portsTouched)
				ports.value = (preset.remote || preset.either).join(' ');
			portsLabel.textContent = preset.either ? _('Game ports (either side)') : _('Game server ports');
			gameInfo.textContent = presetSummary(preset);
			/* the game's recommendation (Apex Legends 2, Call of Duty 0, unknown games 0) */
			if (!burstTouched)
				burst.value = String(preset.burst || 0);
			/* a game that needs a gentler start (Any mobile game: Enforce) */
			if (!modeTouched)
				modeSel.value = preset.mode || 'strict';
			burstHint.textContent = burstAdvice(preset.burst != null ? preset : null);
			if (!nameTouched)
				name.value = preset.name != null ? preset.name : preset.label;
			if (preset.custom && !portsTouched)
				ports.placeholder = _('e.g. 3074 or 30000-45000');
		}

		var devices = [];
		function applyDevice() {
			var manual = !devicePick.options.length || devicePick.value === DEVICE_MANUAL;
			var d = manual ? null : devices.filter(function(x) { return x.mac === devicePick.value; })[0];
			device.style.display = manual ? '' : 'none';
			if (!manual && !d) {
				deviceInfo.textContent = _('Pick the console, PC or phone the game runs on - only that device is filtered.');
				return;
			}
			if (d) {
				deviceInfo.innerHTML = '';
				deviceInfo.appendChild(E('div', { 'style': 'font-family:monospace' }, [
					E('div', {}, 'IPv4: ' + (d.ipv4.join(', ') || '-')),
					E('div', {}, 'IPv6: ' + (d.ipv6.join(', ') || '-')),
					E('div', {}, 'MAC:  ' + d.mac.toUpperCase())
				]));
				deviceInfo.appendChild(E('div', { 'style': 'margin-top:.3em' }, _('Matched by MAC address, so all of these addresses are covered. On an iPhone set "Private Wi-Fi Address" to Fixed (or Off) for your home network.')));
				return;
			}
			deviceInfo.textContent = (manual && !isMac(device.value))
				? _('An IP address only covers that one address. For phones and tablets pick the device from the list (or enter its MAC address) so all of its IPv4 and IPv6 addresses are covered.')
				: _('Matched by MAC address: covers all of the device\'s IPv4 and IPv6 addresses. On an iPhone set "Private Wi-Fi Address" to Fixed (or Off) for your home network; on Android keep the same MAC for your home network.');
		}

		game.addEventListener('change', function() { portsTouched = false; applyPreset(); });
		platform.addEventListener('change', function() { portsTouched = false; applyPreset(); });
		devicePick.addEventListener('change', applyDevice);
		device.addEventListener('input', applyDevice);
		game.value = DEFAULT_PRESET;
		modeSel.value = 'strict';
		applyPreset();
		applyDevice();

		/* devices the router knows (DHCP / neighbours) - none is picked until
		   the person picks one: a zone for the wrong device filters nothing */
		loadDevices().then(function(list) {
			if (!list.length)
				return;
			devices = list;
			self.devList = list;
			devicePick.appendChild(E('option', { 'value': '', 'disabled': 'disabled', 'hidden': 'hidden' }, _('Choose a device…')));
			list.forEach(function(d) {
				devicePick.appendChild(E('option', { 'value': d.mac }, deviceLabel(d)));
			});
			devicePick.appendChild(E('option', { 'value': DEVICE_MANUAL }, _('Enter an address manually…')));
			devicePick.selectedIndex = 0;
			devicePick.style.display = '';
			applyDevice();
		});

		/* the region: a circle around a place, there from the start - or drawn afterwards */
		var pick = this.locationPicker(), around = store('newRegion') ? store('newRegion') === 'place' : !!this.home();
		var later = E('p', { 'style': 'font-size:90%;opacity:.8;margin:.5em 0 0' },
			_('After creating the zone, draw your region on the map and press Save & Apply. Until a region is drawn, every server is blocked (except your whitelist).'));
		function kind(value, text) {
			var b = E('input', { 'type': 'radio', 'name': 'lf-nz-region', 'class': 'lf-nz-' + value, 'change': function() { around = value === 'place'; store('newRegion', value); showKind(); } });
			b.checked = around === (value === 'place');
			return E('label', {}, [ b, E('span', {}, text) ]);
		}
		function showKind() {
			pick.node.style.display = around ? '' : 'none';
			later.style.display = around ? 'none' : '';
		}
		var kinds = E('div', { 'class': 'lf-loc-kind' }, [ kind('place', _('A circle around a location')), kind('draw', _('I will draw it on the map')) ]);
		showKind();
		ui.showModal(_('New zone'), [
			E('p', {}, _('A zone is one game on one of your devices. Pick the game to fill in its ports - or "Any game" if it is not listed.')),
			row(_('Game'), [ game, gameInfo ]),
			platformRow,
			row(_('Device'), [ devicePick, device, deviceInfo ]),
			row(_('Name'), [ name ]),
			E('div', { 'style': 'display:flex;gap:1em;flex-wrap:wrap' }, [
				E('div', { 'style': 'flex:1 1 240px' }, row(portsLabel, [ ports ])),
				E('div', {}, row(_('Protocol'), [ proto ]))
			]),
			row(_('Filtering'), [ modeSel ]),
			row(_('Open for server tests'), [
				E('div', { 'style': 'display:flex;gap:.5em;align-items:center;flex-wrap:wrap' }, [
					_('more than'), burst, _('servers at once opens the zone for'), burstOpen, _('seconds')
				]),
				E('div', { 'style': 'font-size:90%;opacity:.8;margin-top:.3em' },
					_('Lets every server through for a moment when the game tests many data centres at once (0 = off).')),
				burstHint
			]),
			row(_('Region'), [ kinds, pick.node, later ]),
			error,
			E('div', { 'class': 'right' }, [
				leaveButton(_('Cancel')), ' ',
				E('button', {
					'class': 'cbi-button cbi-button-positive important',
					'click': function() {
						var dev = (devicePick.options.length && devicePick.value !== DEVICE_MANUAL) ? devicePick.value : device.value.trim();
						var label = name.value.trim() || preset.label, list = parsePorts(ports.value);
						if (needsPlatform(preset) && !platform.value)
							return (error.textContent = _('Choose the device type - %s.').format(_('PC or a console')));
						if (!validDevice(dev))
							return (error.textContent = _('Pick a device, or enter a valid IPv4/IPv6 or MAC address.'));
						if (list === null)
							return (error.textContent = _('Ports must be numbers (1-65535) or ranges like 30000-45000.'));
						if (preset.custom && !list.length)
							return (error.textContent = _('Custom: enter the game\'s server ports.'));
						if (preset.custom && !name.value.trim())
							return (error.textContent = _('Custom: give the zone a name.'));
						var bn = parseInt(burst.value || '0', 10), bo = parseInt(burstOpen.value || '20', 10);
						if (!isFinite(bn) || bn < 0 || bn > 10000 || !isFinite(bo) || bo < 1 || bo > 3600)
							return (error.textContent = _('Open for server tests: 0-10000 servers and 1-3600 seconds.'));
						if (around && pick.problem())
							return (error.textContent = pick.problem());

						var sid = createZone(uci, {
							label: label, device: dev, proto: proto.value,
							mode: modeSel.value === 'monitor' ? 'monitor' : 'enforce',
							strict: modeSel.value === 'strict',
							remotePorts: preset.either ? [] : list,
							eitherPorts: preset.either ? list : [],
							burst: bn, burstOpen: bo, game: preset.id,
							platform: needsPlatform(preset) ? platform.value : ''
						});
						self.circles[sid] = [];
						self.polygons[sid] = [];
						ui.hideModal();
						self.refreshZoneSelect();
						self.showZone(sid);
						if (around) {
							pick.apply();
							self.placeCircle(pick.place(), pick.km());
						}
						else
							self.setDrawMode('circle');
						self.stage(true);
					}
				}, _('Create zone'))
			])
		]);
		window.setTimeout(function() { game.focus(); }, 50);
	},

	handleSave: function() {
		var self = this;
		window.clearTimeout(this.stageTimer);
		Object.keys(this.dirty).forEach(function(zone) { self.writeRegions(zone); });
		this.dirty = {};
		var saved = (this.saveChain || Promise.resolve()).then(function() {
			return self.saveUci();
		}).then(function(r) {
			self.saving = false;
			/* (the router's answer, not a guess: after "Save" alone the changes still wait for
			   Save & Apply - which loads the page anew when it is through) */
			if (typeof uci.changes === 'function')
				L.resolveDefault(uci.changes(), null).then(function(c) {
					if (c && !self.saving)
						self.pendingApply = !!(c.lobbyfence && c.lobbyfence.length);
					self.updateNotice();
				});
			return r;
		}, function(err) {
			self.saving = false;
			self.updateNotice();
			throw err;
		});
		/* (the next change waits for this save too: two at once sent the same things twice) */
		this.saveChain = saved.catch(function() {});
		return saved;
	},

	/* "Reset": throw away the saved-but-not-applied LobbyFence changes (after a save
	   that is still under way: it would put its change back) */
	handleReset: function() {
		window.clearTimeout(this.stageTimer);
		return Promise.resolve(this.saveChain).then(function() {
			return L.resolveDefault(callRevert('lobbyfence'), null);
		}).then(function() {
			window.location.reload();
		});
	}
});
