/*
 * LobbyFence's pages in the router's language (OpenWrt / LuCI, Asuswrt-Merlin,
 * DD-WRT; FreshTomato has no language setting - there the browser's language).
 * The text is written in English; i18n-<language>.json next to this file
 * (FreshTomato: .txt) holds a language's translations (English text ->
 * translation; in the source: i18n/<language>.json). A language without a catalog, and any text a catalog
 * doesn't have, stays English.
 *
 *   LFI18N.ready      a promise: the catalog is loaded (or English it is) -
 *                     fetched the first time a page asks for it
 *   LFI18N.lang       the page's language then ('en', 'zh-cn', ...)
 *   LFI18N.locale     that language for numbers and dates ('en-GB', 'de', 'zh-CN' ...)
 *   LFI18N.tr(s)      the translation of s, or null
 *   LFI18N.num(n, o)  a number written the language's way: 14,613 - 14.613
 *                     (German) - 14 613 (French); o: Intl.NumberFormat options
 *   LFI18N.fmt(s, …)  s.format(…) with each %d number written that way
 *   LFI18N.zoneName(label, game)  a zone's name as the page shows it: one named
 *                     after its game on an English page ("Fortnite") shows the
 *                     game's name in the page's language (포트나이트)
 *   LFI18N.apply(el)  the fixed text of a page: elements with data-lf-i18n
 *                     (their text) or data-lf-i18n-title (their title)
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
(function(window, document) {
	'use strict';
	if (window.LFI18N)
		return;

	/* the languages there is a catalog for (i18n-<code>.json); Portuguese is
	   Brazilian Portuguese, for Portugal too */
	var LANGS = [ 'de', 'es', 'fr', 'it', 'ja', 'ko', 'pt-br', 'ru', 'tr', 'zh-cn', 'zh-tw' ];

	/* the routers' own names for their languages */
	var ASUS = {       /* Asuswrt-Merlin: nvram preferred_lang */
		BR: 'pt-br', CN: 'zh-cn', CZ: 'cs', DA: 'da', DE: 'de', EN: 'en', ES: 'es', FI: 'fi', FR: 'fr', HU: 'hu',
		IT: 'it', JP: 'ja', KR: 'ko', MS: 'ms', NL: 'nl', NO: 'nb', PL: 'pl', RO: 'ro', RU: 'ru', SL: 'sl',
		SV: 'sv', TH: 'th', TR: 'tr', TW: 'zh-tw', UK: 'uk', AR: 'ar', HE: 'he', VI: 'vi', ID: 'id'
	};
	var DDWRT = {      /* DD-WRT: nvram language */
		english: 'en', chinese_simplified: 'zh-cn', chinese_traditional: 'zh-tw', german: 'de', french: 'fr',
		spanish: 'es', italian: 'it', japanese: 'ja', korean: 'ko', polish: 'pl', portuguese_braz: 'pt-br',
		brazilian: 'pt-br', portuguese: 'pt', russian: 'ru', dutch: 'nl', swedish: 'sv', hungarian: 'hu',
		turkish: 'tr', latvian: 'lv', romanian: 'ro', croatian: 'hr', slovenian: 'sl', serbian: 'sr',
		catalan: 'ca', danish: 'da', finnish: 'fi', norwegian: 'nb', czech: 'cs', ukrainian: 'uk',
		greek: 'el', estonian: 'et', lithuanian: 'lt', bulgarian: 'bg', hebrew: 'he', arabic: 'ar'
	};

	/* any spelling of a language ("zh_CN", "zh-Hans-CN", "pt-BR", "CN", "german")
	   -> one of LANGS, 'en', or null (a language there is no catalog for) */
	function pick(raw) {
		var s = String(raw == null ? '' : raw).trim(), c, m;
		if (!s)
			return null;
		if (/^[A-Z]{2}$/.test(s) && ASUS[s])
			c = ASUS[s];
		else if (DDWRT[s.toLowerCase()])
			c = DDWRT[s.toLowerCase()];
		else
			c = s.toLowerCase().replace(/_/g, '-');
		/* Chinese: simplified (mainland, Singapore) or traditional (Taiwan, Hong Kong, Macau) */
		if (/^zh(-|$)/.test(c))
			c = /(^|-)(hant|tw|hk|mo)(-|$)/.test(c) ? 'zh-tw' : 'zh-cn';
		if (c === 'en' || /^en-/.test(c))
			return 'en';
		if (LANGS.indexOf(c) >= 0)
			return c;
		m = c.split('-')[0];
		if (LANGS.indexOf(m) >= 0)
			return m;
		/* a catalog for a region of the language ("pt" -> "pt-br") */
		for (var i = 0; i < LANGS.length; i++)
			if (LANGS[i].split('-')[0] === m)
				return LANGS[i];
		return null;
	}

	/* the router's language: LuCI's page (<html lang>), the router's setting
	   handed to the page (Merlin: a meta tag the router fills in; DD-WRT: the
	   link from My Page) - null where the router has none (FreshTomato) */
	function routerLang() {
		var ok = /^[A-Za-z_-]{2,24}$/, meta = document.querySelector && document.querySelector('meta[name="lf-router-lang"]'), v;
		if (window.LF_ROUTER_LANG && ok.test(window.LF_ROUTER_LANG))
			return window.LF_ROUTER_LANG;
		if (meta && ok.test(meta.getAttribute('content') || ''))
			return meta.getAttribute('content');
		/* Merlin: its own pages have it in a form field (the page around ours too) */
		if (window.LF_PLATFORM === 'merlin') {
			try {
				v = document.getElementById('preferred_lang') ||
					(window.parent !== window && window.parent.document.getElementById('preferred_lang'));
				if (v && ok.test(v.value || ''))
					return v.value;
			} catch (e) {}
		}
		if (!window.LF_PLATFORM && document.documentElement)
			return document.documentElement.getAttribute('lang');
		return null;
	}

	function chosen() {
		var r, list, i, c;
		if (window.LF_LANG)                       /* (tests) */
			return pick(window.LF_LANG) || 'en';
		r = routerLang();
		if (r)
			return pick(r) || 'en';                /* a language there is no catalog for: English */
		/* no language on the router: the browser's */
		list = (navigator.languages && navigator.languages.length) ? navigator.languages : [ navigator.language || 'en' ];
		for (i = 0; i < list.length; i++) {
			c = pick(list[i]);
			if (c)
				return c;
		}
		return 'en';
	}

	/* LuCI compares text with its spaces and line breaks tidied up; so do we */
	function norm(s) {
		return String(s).trim().replace(/[ \t\n]+/g, ' ');
	}

	/* where this file is (the catalogs are next to it): its <script>, or what
	   the page that fetched it says (LuCI's pages: map.js, zones.js) */
	var here = window.LF_I18N_SRC || (document.currentScript && document.currentScript.src) || '';
	var dir = here.replace(/[?#].*$/, '').replace(/[^/]*$/, '');
	var lang = 'en', cat = null, failed = null, started = null;

	/* the catalog, fetched once - when a page first asks (the page has said
	   which router it is on by then) */
	function load() {
		if (started)
			return started;
		lang = chosen();
		if (lang === 'en' || !dir || typeof window.fetch !== 'function')
			return (started = Promise.resolve());
		/* (FreshTomato's web server serves no .json: there it is i18n-<code>.txt) */
		started = window.fetch(dir + 'i18n-' + lang + (window.LF_PLATFORM === 'tomato' ? '.txt' : '.json'),
			{ credentials: 'same-origin', cache: 'no-cache' }).then(function(r) {
			if (!r.ok)
				throw new Error('HTTP ' + r.status);
			return r.json();
		}).then(function(d) {
			cat = {};
			Object.keys(d || {}).forEach(function(k) {
				if (typeof d[k] === 'string' && d[k] !== '')
					cat[norm(k)] = d[k];
			});
		}).catch(function(err) {
			failed = String(err && err.message || err);
			lang = 'en';
			if (window.LF_ERRORS)
				window.LF_ERRORS.push({ t: Date.now(), kind: 'i18n', msg: 'translations not loaded: ' + failed, n: 1 });
		}).then(function() {
			/* LobbyFence's own pages (not LuCI's): their language, for the right
			   fonts (Chinese, Japanese and Korean share characters, not their shapes) */
			if (window.LF_PLATFORM && document.documentElement && lang !== 'en')
				document.documentElement.setAttribute('lang', lang === 'zh-cn' ? 'zh-Hans' : lang === 'zh-tw' ? 'zh-Hant' : lang);
		});
		return started;
	}

	function tr(s) {
		if (!cat || s == null)
			return null;
		var str = String(s), k = norm(str), t, lead, trail;
		if (!Object.prototype.hasOwnProperty.call(cat, k))
			return null;
		t = cat[k];
		/* spaces at either end of the English (text joins it there) stay - not
		   after a full-width mark, which has its own space */
		lead = /^[ \t\n]*/.exec(str)[0];
		trail = /[ \t\n]*$/.exec(str)[0];
		if (lead && !/^[ \t\n]/.test(t))
			t = lead + t;
		if (trail && !/[ \t\n\u3000-\u303f\uff01-\uff0f\uff1a-\uff1f]$/.test(t))
			t = t + trail;
		return t;
	}

	/* the language for numbers and dates: the browser's own variant of it where
	   the browser has one (en-GB, de-AT, fr-CA ...), else the language as such */
	var REGION = { 'zh-cn': 'zh-CN', 'zh-tw': 'zh-TW', 'pt-br': 'pt-BR' };
	var localeOf = {};
	function locale() {
		var want = REGION[lang] || lang, list, i, l;
		if (localeOf[lang])
			return localeOf[lang];
		if (want.indexOf('-') < 0) {
			list = (navigator.languages && navigator.languages.length) ? navigator.languages : [ navigator.language || '' ];
			for (i = 0; i < list.length; i++) {
				l = String(list[i] || '');
				if (l.toLowerCase().split('-')[0] === want && /^[A-Za-z]{2,3}(-[A-Za-z0-9]{1,8})+$/.test(l)) {
					try {
						if (Intl.NumberFormat.supportedLocalesOf([ l ]).length) {
							want = l;
							break;
						}
					} catch (e) {}
				}
			}
		}
		return (localeOf[lang] = want);
	}

	var numFmt = {};
	function num(n, opts) {
		var v = +n, loc = locale(), key = loc + ' ' + JSON.stringify(opts || null);
		if (n === null || n === '' || typeof n === 'boolean' || !isFinite(v))
			return String(n == null ? '' : n);
		try {
			if (!numFmt[key])
				numFmt[key] = new Intl.NumberFormat(loc, opts);
			return numFmt[key].format(v);
		}
		catch (e) {
			return String(v);
		}
	}

	/* LuCI's String.format(), with each plain %d written as num() writes it
	   (format() itself writes digits only: "14613" in every language) */
	function fmt(s) {
		var args = Array.prototype.slice.call(arguments, 1), k = 0;
		s = String(s).replace(/%('.|0| )?(-)?(\d+)?(\.\d+)?([%a-zA-Z])/g, function(all, pad, minus, width, prec, type) {
			var i;
			if (type === '%')
				return all;
			i = k++;
			if (all !== '%d' || i >= args.length)
				return all;
			args[i] = num(Math.floor(+args[i] || 0));
			return '%s';
		});
		if (typeof s.format === 'function')
			return s.format.apply(s, args);
		k = 0;
		return s.replace(/%([%s])/g, function(all, t) { return t === '%' ? '%' : String(args[k++]); });
	}

	/* The games' English names by their ids - the map page's list (PRESETS in
	   map.js: its name, its short name, names it had before; tests/luci_js_test.js
	   checks they are the same). A zone is named after its game when it is made;
	   one made on an English page keeps the English name on the router. */
	var GAMES = {
		any_udp: [ 'Any game (all UDP traffic)', 'Any game' ],
		any_mobile: [ 'Any mobile game (TCP 443 + mobile game ports)', 'Mobile games' ],
		apex: [ 'Apex Legends', null ],
		arcraiders: [ 'ARC Raiders', null ],
		battlefield: [ 'Battlefield series', null ],
		cod: [ 'Call of Duty series', null ],
		valve: [ 'Counter-Strike 2 / Dota 2', null ],
		dbd: [ 'Dead by Daylight', null ],
		eafc: [ 'EA SPORTS FC 26', null ],
		fortnite: [ 'Fortnite', null ],
		lol: [ 'League of Legends', null ],
		marvelrivals: [ 'Marvel Rivals', null ],
		minecraft: [ 'Minecraft', null ],
		overwatch: [ 'Overwatch', null, 'Overwatch 2' ],
		pubg: [ 'PUBG: BATTLEGROUNDS', 'PUBG' ],
		r6: [ 'Rainbow Six Siege X', null ],
		roblox: [ 'Roblox', null ],
		rocketleague: [ 'Rocket League', null ],
		gta: [ 'Rockstar Games', null ],
		thefinals: [ 'THE FINALS', null ],
		valorant: [ 'VALORANT', null ],
		dbx2: [ 'Dragon Ball Xenoverse 2', null ],
		dbsz: [ 'Dragon Ball: Sparking! ZERO', null ],
		ggst: [ 'Guilty Gear -Strive-', null ],
		mk1: [ 'Mortal Kombat 1', null ],
		sf6: [ 'Street Fighter 6', null ],
		smash: [ 'Super Smash Bros. Ultimate', null ],
		tekken8: [ 'TEKKEN 8', null ],
		aov: [ 'Arena of Valor', null ],
		codm: [ 'Call of Duty: Mobile', null ],
		supercell: [ 'Clash Royale / Clash of Clans', null ],
		fortnite_m: [ 'Fortnite (mobile)', null ],
		freefire: [ 'Free Fire', null ],
		mlbb: [ 'Mobile Legends: Bang Bang', null ],
		pubgm: [ 'PUBG Mobile', null ],
		roblox_m: [ 'Roblox (mobile)', null ]
	};
	function zoneName(label, game) {
		var g = Object.prototype.hasOwnProperty.call(GAMES, game) ? GAMES[game] : null, i, t;
		label = label == null ? '' : String(label);
		if (!g || !label || (i = g.indexOf(label)) < 0)
			return label;
		/* (a name it had before: the one it has now) */
		t = tr(i < 2 ? label : (g[1] || g[0]));
		return t != null ? t : label;
	}

	function apply(root) {
		root = root || document;
		if (!root.querySelectorAll)
			return;
		Array.prototype.forEach.call(root.querySelectorAll('[data-lf-i18n]'), function(el) {
			var k = el.getAttribute('data-lf-i18n') || el.textContent;
			el.setAttribute('data-lf-i18n', k);
			var t = tr(k);
			if (t != null)
				el.textContent = t;
		});
		Array.prototype.forEach.call(root.querySelectorAll('[data-lf-i18n-title]'), function(el) {
			var k = el.getAttribute('data-lf-i18n-title') || el.getAttribute('title') || '';
			el.setAttribute('data-lf-i18n-title', k);
			var t = tr(k);
			if (t != null)
				el.setAttribute('title', t);
		});
	}

	window.LFI18N = {
		get lang() { return lang; },
		get locale() { return locale(); },
		get failed() { return failed; },
		get ready() { return load(); },
		load: load,
		tr: tr,
		num: num,
		fmt: fmt,
		zoneName: zoneName,
		get games() { return GAMES; },
		apply: apply,
		pick: pick
	};
})(window, document);
