// Checks for the LuCI views without a browser: syntax, map geometry, the
// MapLibre module loader and the "new zone" flow.   usage: node luci_js_test.js
'use strict';
const fs = require('fs');
const path = require('path');
const assert = require('assert');

const VIEWS = path.join(__dirname, '../luci-app-lobbyfence/htdocs/luci-static/resources/view/lobbyfence');
let failures = 0;
function check(name, fn) {
	return Promise.resolve().then(fn).then(
		() => console.log('PASS: ' + name),
		(e) => { failures++; console.log('FAIL: ' + name + ' - ' + e.message); });
}

// LuCI loads a view as the body of a function and calls it with the
// required modules - do the same here. `edit` may patch the source first.
function loadView(file, deps, exportHelpers, edit) {
	let src = fs.readFileSync(path.join(VIEWS, file), 'utf8');
	if (edit) src = edit(src);
	if (exportHelpers)
		src = src.replace(/return view\.extend\(\{/, 'return { helpers: { ' + exportHelpers.map((h) => h + ': ' + h).join(', ') +
			' }, view: view.extend({').replace(/\}\);\s*$/, '}) };\n');
	return new Function(...Object.keys(deps), src)(...Object.values(deps));
}

// --- tiny browser + LuCI stand-ins
global.window = global;
global.L = {
	resource: (p) => '/luci-static/resources/' + p,
	toArray: (v) => (v == null ? [] : Array.isArray(v) ? v : String(v).split(/\s+/).filter(Boolean)),
	resolveDefault: (p, d) => Promise.resolve(p).catch(() => d)
};
global._ = (s) => s;
String.prototype.format = function () { let i = 0; const a = arguments; return this.replace(/%[sd]/g, () => a[i++]); };
const links = [];
global.document = {
	head: { appendChild: (el) => links.push(el) },
	createElement: (tag) => ({ tag, setAttribute() {}, textContent: '' }),
	getElementById: () => null,
	querySelector: () => null
};
const stubs = {
	view: { extend: (o) => o }, uci: { get: () => null }, fs: {}, ui: {}, form: {},
	rpc: { declare: () => () => Promise.resolve({}) }, poll: { add() {} },
	network: { getHostHints: () => Promise.resolve(null) }
};
const HELPERS = [ 'edgeNames', 'countryPlaces', 'NAMES_FIRST', 'NAMES_LAST', 'readableSize', 'nameSize', 'nameGrow', 'drawRatio', 'softwareGl', 'frameTime', 'crispText', 'crispNames', 'distanceKm', 'circleMerc', 'inCircle', 'circleReach', 'circlePoint', 'circleThrough', 'circleCoverKm', 'circleHandle', 'circleShape', 'circleBounds', 'wrapLon', 'parseCircles', 'formatCircle', 'parseServers',
	'validAddress', 'parsePorts', 'portRanges', 'inRanges', 'rangesSize', 'rangesText', 'playedMinutes', 'portsShareText', 'seenOnMap', 'peerGame', 'inServerNetwork', 'inNetworks', 'RELAY_NETWORKS', 'RELAY_PORTS', 'newerVersion', 'sectionName', 'createZone', 'loadMaplibre', 'importModule', 'MAPLIBRE_BASES',
	'themedStyle', 'drawableNames', 'readableLabels', 'inkOn', 'rasterStyle', 'addStateLayers', 'STATE_SETS', 'themeFx', 'THEMES', 'THEME_ORDER', 'mapPlaces', 'iceEdge', 'clearSea', 'SKY_PARTS', 'skyBack', 'DEFAULT_THEME', 'flag', 'ago', 'ringBounds',
	'PRESETS', 'PRESET_GROUPS', 'DEFAULT_PRESET', 'presetById', 'presetSummary', 'burstAdvice', 'presetOn', 'needsPlatform', 'PLATFORMS', 'isMac', 'validDevice',
	'mercY', 'normalizePolygon', 'inPolygon', 'parsePolygons', 'formatPolygon', 'v4num', 'v6groups', 'cidrMatch', 'inList',
	'edgeKind', 'alignedKind', 'straightenPolygon', 'mercArea', 'satelliteStyle', 'useCachedMapTiles', 'globeOverview',
	'parseAddressList', 'deviceLabel', 'RANGES', 'addExtraLabels', 'WORLD_BOUNDS', 'spaceColor', 'mixHex',
	'execList', 'zoneDevices', 'zoneTypes', 'typePorts', 'presetPorts', 'samePorts', 'setZoneDevices', 'zoneTypePorts', 'portsText', 'setGameAllow' ];

// even-odd point in polygon on plain lon/lat (what the map draws in mercator)
function inRing(ring, lon, lat) {
	let inside = false;
	for (let i = 0, j = ring.length - 1; i < ring.length; j = i++) {
		const [ xi, yi ] = ring[i], [ xj, yj ] = ring[j];
		if ((yi > lat) !== (yj > lat) && lon < (xj - xi) * (lat - yi) / (yj - yi) + xi)
			inside = !inside;
	}
	return inside;
}
// a polygon's rings (outer and holes), even-odd
const inRings = (rings, lon, lat) => rings.filter((r) => inRing(r, lon, lat)).length % 2 === 1;
// drawn polygons may extend past +-180; a point shows inside if any world copy is inside
const inDrawn = (rings, lon, lat) => [ -360, 0, 360 ].some((k) => inRings(rings, lon + k, lat));

(async () => {
	for (const f of [ 'map.js', 'zones.js' ])
		await check('syntax ' + f, () => { loadView(f, stubs); });

	await check('no Leaflet left in the views', () => {
		for (const f of [ 'map.js', 'zones.js' ])
			assert(!/leaflet/i.test(fs.readFileSync(path.join(VIEWS, f), 'utf8')), f);
	});

	const mod = loadView('map.js', stubs, HELPERS);
	const h = mod.helpers, v = mod.view;

	await check('MapLibre pinned to an exact version on two CDNs', () => {
		assert.strictEqual(h.MAPLIBRE_BASES.length, 2);
		h.MAPLIBRE_BASES.forEach((b) => assert(/maplibre-gl@\d+\.\d+\.\d+\/dist$/.test(b), b));
	});

	await check('a long address list goes to the router in runs rpcd takes (under 1024 characters, under 255 words), in order, all of it', async () => {
		const calls = [];
		stubs.fs.exec = (cmd, args) => { calls.push([ cmd, args ]); return Promise.resolve({ code: 0, stdout: 'ok' }); };
		const ips = [];
		for (let i = 0; i < 400; i++) ips.push('203.' + (i % 250) + '.' + (i * 7 % 250) + '.' + (100 + i % 150));
		ips.push('2001:db8:1234:5678:9abc:def0:1234:5678');
		const out = await h.execList('/usr/sbin/lobbyfence', [ 'remove-servers', 'call_of_duty' ], ips);
		assert(calls.length > 1 && out.length === calls.length, calls.length);
		calls.forEach(([ cmd, args ]) => {
			assert.deepStrictEqual(args.slice(0, 2), [ 'remove-servers', 'call_of_duty' ]);
			assert((cmd + ' ' + args.join(' ')).length < 1024, (cmd + ' ' + args.join(' ')).length);
			assert(args.length + 1 < 255);
		});
		assert.deepStrictEqual([].concat(...calls.map((c) => c[1].slice(2))), ips);
		// no addresses (a whole list): one run
		calls.length = 0;
		await h.execList('/usr/sbin/lobbyfence', [ 'remove-servers', 'apex' ], []);
		assert.deepStrictEqual(calls, [ [ '/usr/sbin/lobbyfence', [ 'remove-servers', 'apex' ] ] ]);
		// a run that fails stops the rest, and is the last answer
		calls.length = 0;
		stubs.fs.exec = (cmd, args) => { calls.push(args); return Promise.resolve({ code: calls.length === 2 ? 1 : 0 }); };
		const bad = await h.execList('/usr/sbin/lobbyfence', [ 'forget', 'z1' ], ips);
		assert.strictEqual(calls.length, 2);
		assert.strictEqual(bad[bad.length - 1].code, 1);
		delete stubs.fs.exec;
	});

	await check('distance Frankfurt-Paris ~ 479 km', () => {
		const d = h.distanceKm(50.1109, 8.6821, 48.8566, 2.3522);
		assert(Math.abs(d - 479) < 3, d);
	});

	// circles are round on the flat (Mercator) map; the router decides in the same plane
	const mercOf = (lat) => { const la = Math.max(-85.05, Math.min(85.05, lat)) * Math.PI / 180; return Math.log((1 + Math.sin(la)) / Math.cos(la)); };
	await check('circle: the radius is the distance east-west at its middle', () => {
		for (const c of [ { lat: 50.11, lon: 8.68, r: 800 }, { lat: 0, lon: 0, r: 5000 }, { lat: -60, lon: 120, r: 1500 } ]) {
			const p = h.circlePoint(c, 90);
			assert(Math.abs(p[1] - c.lat) < 1e-9, 'east of the middle on its parallel');
			const along = (p[0] - c.lon) * Math.PI / 180 * 6371.0088 * Math.cos(c.lat * Math.PI / 180);
			assert(Math.abs(along - c.r) < 1e-6, along);
		}
	});
	await check('circle: round on the flat map - its edge all the same distance from the middle there', () => {
		const c = { lat: 40, lon: -100, r: 6000 }, m = h.circleMerc(c);
		for (let a = 0; a < 360; a += 15) {
			const p = h.circlePoint(c, a), dx = (p[0] - c.lon) * Math.PI / 180, dy = mercOf(p[1]) - m.y;
			assert(Math.abs(Math.hypot(dx, dy) - m.r) < 1e-9, a);
		}
		// as wide as tall on the map (it was an oval: taller than wide)
		const n = h.circlePoint(c, 0), e = h.circlePoint(c, 90);
		assert(Math.abs((mercOf(n[1]) - m.y) - (e[0] - c.lon) * Math.PI / 180) < 1e-9);
	});
	await check('circle: a point dragged to sets the radius and where the handle sits', () => {
		const c = { lat: 35, lon: 20, r: 1000 };
		for (const a of [ 90, 45, -120, 180 ]) {
			const p = h.circlePoint({ lat: 35, lon: 20, r: 4321 }, a), t = h.circleThrough(c, p[1], p[0]);
			assert(Math.abs(t.r - 4321) < 1e-6 && Math.abs(((t.a - a + 540) % 360) - 180) < 1e-6, JSON.stringify([ a, t ]));
		}
	});

	// compare drawn polygons with the router's rule (lobbyfence.awk in_circle)
	function shapeMatches(c, label) {
		const s = h.circleShape(c, 180), m = h.circleMerc(c);
		s.rings.forEach((r, i) => assert.deepStrictEqual(r[0], r[r.length - 1], label + ': ring ' + i + ' not closed'));
		let wrong = 0, total = 0;
		for (let lat = -84; lat <= 84; lat += 3)
			for (let lon = -179; lon <= 179; lon += 3) {
				if (Math.abs(h.circleReach(c, lat, lon) - 1) < 0.04) continue;   // skip the boundary band
				total++;
				if (inDrawn(s.rings, lon, lat) !== h.inCircle(c, lat, lon)) wrong++;
			}
		assert(wrong === 0, label + ': ' + wrong + ' of ' + total + ' sample points disagree');
		// the outline is the circle's own edge: never along a cut (the top / bottom of the map, the far side of a
		// circle wider than the world) - a user's recording showed a line from the circle straight up the map
		s.edge.forEach((run) => run.forEach((p, i) => {
			const dx = ((p[0] - c.lon + 540) % 360 - 180) * Math.PI / 180, dy = mercOf(p[1]) - m.y;
			const onEdge = Math.abs(Math.hypot(dx, dy) - m.r) < 1e-6;
			assert(onEdge || i === 0 || i === run.length - 1, label + ': outline off the edge ' + JSON.stringify(p));
		}));
		s.rings.concat(s.edge).forEach((r) => r.forEach((p) => assert(Math.abs(p[0]) <= 360, label + ': ' + p[0])));
		return s;
	}
	await check('circle polygon: ordinary circle', () => shapeMatches({ lat: 50.11, lon: 8.68, r: 800 }, 'Frankfurt'));
	await check('circle polygon: across the antimeridian', () => shapeMatches({ lat: -17.7, lon: 178.1, r: 1500 }, 'Fiji'));
	await check('circle polygon: big ones, middle anywhere', () => {
		for (const lon of [ -179, -41.6, 0, 95, 179.5 ])
			[ [ 23.75, 10646 ], [ 5.2, 8700 ], [ -30, 7000 ], [ 60, 4000 ] ].forEach(([ lat, r ]) => shapeMatches({ lat, lon, r }, lat + ',' + lon + ',' + r));
	});
	await check('circle polygon: past the top of the map - cut there at latitude 90 (a globe fills its pole cap from it), no line along the cut', () => {
		const s = shapeMatches({ lat: 75, lon: 30, r: 3000 }, 'Svalbard');
		assert(s.rings[0].some((p) => p[1] === 90), 'cut at 90');
		assert(!s.edge.some((run) => run.some((p) => p[1] > 85.06)), 'outline over the cut');
		assert(s.edge.length === 1 && s.edge[0].length < 180, 'one outline, the circle\'s own part');
		const b = shapeMatches({ lat: -70, lon: -60, r: 4000 }, 'Antarctic');
		assert(b.rings[0].some((p) => p[1] === -90));
	});
	await check('circle polygon: wider than the world - one world round its middle, no line down the far side', () => {
		const c = { lat: 40, lon: 0, r: 18000 }, s = shapeMatches(c, 'huge');
		const xs = s.rings[0].map((p) => p[0]);
		assert(Math.abs(Math.max(...xs) - Math.min(...xs) - 360) < 1e-9, 'a world wide');
		assert(h.inCircle(c, 0, 180) && h.inCircle(c, 0, -179.9), 'the far side, inside');
		assert(!s.edge.some((run) => run.some((p, i) => i > 0 && i < run.length - 1 && Math.abs(Math.abs(p[0]) - 180) < 1e-6)), 'no outline down the far side');
	});
	await check('circle: grown far enough it takes in the whole map, from anywhere (it was capped at 20 000 km, short of that)', () => {
		for (const [ lat, lon ] of [ [ 0, 0 ], [ 35.5, 6.6 ], [ -60, 170 ], [ 84, -40 ], [ 90, 0 ] ]) {
			const c = { lat, lon, r: h.circleCoverKm({ lat, lon }) };
			for (let la = -90; la <= 90; la += 5)
				for (let lo = -180; lo <= 180; lo += 5)
					assert(h.inCircle(c, la, lo), JSON.stringify([ c, la, lo ]));
			const s = h.circleShape(c);
			assert.strictEqual(s.edge.length, 0, 'no outline left on the map');
			assert(!h.inCircle({ lat, lon, r: c.r * 0.97 }, lat > 0 ? -90 : 90, lon + 180), 'and no more than needed');
			// its handle stays on the map, to make it smaller again
			for (const a of [ 0, 90, 200 ]) {
				const p = h.circleHandle(c, a);
				assert(Math.abs(p[1]) <= 84.0001 && Math.abs(p[0]) <= 179.0001, JSON.stringify([ a, p ]));
			}
		}
		assert(h.circleCoverKm({ lat: 0, lon: 0 }) > 20000, 'past the old cap');
		// dragged past the world's side: no shrinking round the world, and once it is as wide as the world, `out`
		const w = { lat: 30, lon: 10, r: 1000 };
		assert(h.circleThrough(w, 30, 200).r > h.circleThrough(w, 30, 185).r - 1e-6, 'no shrinking past the side');
		assert(h.circleThrough(w, 30, 200).out && !h.circleThrough(w, 30, 100).out && !h.circleThrough(w, 84, 30).out);
		// an ordinary circle's handle is on its edge
		const c = { lat: 50, lon: 8, r: 800 }, p = h.circleHandle(c, 90), q = h.circlePoint(c, 90);
		assert(Math.abs(p[0] - q[0]) < 1e-9 && Math.abs(p[1] - q[1]) < 1e-9);
	});
	await check('circle polygon: more points on a big circle, the same 96 on a small one', () => {
		assert.strictEqual(h.circleShape({ lat: 50, lon: 8, r: 800 }).rings[0].length, 97);
		assert.strictEqual(h.circleShape({ lat: 50, lon: 8, r: 15000 }).rings[0].length, 361);
	});

	await check('parseCircles keeps valid, drops junk', () => {
		const c = h.parseCircles([ '50.1,8.6,800', 'x,1,2', '95,0,10', '1,2', '10,20,-5', '-33.9,151.2,1500' ]);
		assert.deepStrictEqual(c, [ { lat: 50.1, lon: 8.6, r: 800 }, { lat: -33.9, lon: 151.2, r: 1500 } ]);
	});
	await check('formatCircle rounds and wraps longitude', () => {
		assert.strictEqual(h.formatCircle({ lat: 50.123456, lon: -8.5, r: 799.6 }), '50.1235,-8.5000,800');
		assert.strictEqual(h.formatCircle({ lat: 0, lon: 190, r: 10 }), '0.0000,-170.0000,10');
	});
	await check('parseServers keeps unlocated rows without coordinates', () => {
		const s = h.parseServers('45.1.1.1 in 50.1 8.6 DE 1\n9.9.9.9 pending - - -- 5\n\n80.1.1.1 out 40.7 -74 US 2\n<b> in 1 2 XX 3\n');
		assert.strictEqual(s.length, 3);
		assert.deepStrictEqual(s[1], { ip: '9.9.9.9', state: 'pending', lat: null, lon: null, cc: '', ts: 5 });
		assert.strictEqual(s[2].cc, 'US');
		assert.strictEqual(s[2].ts, 2);
	});

	await check('device address validation', () => {
		[ '192.168.1.50', '10.0.0.0/24', 'fd00::100', '2001:db8::/64' ].forEach((a) => assert(h.validAddress(a), a));
		[ '', 'console', '192.168.1', '300.1.1.1', '1.2.3.4/33', '0.0.0.0/0', '1.2.3.4/00', 'fd00::1::2', 'fd00::/129', '::/0' ].forEach((a) => assert(!h.validAddress(a), a));
	});
	await check('every preset is well formed', () => {
		const groups = h.PRESET_GROUPS.map((g) => g[0]), ids = new Set();
		assert(h.PRESETS.length >= 15, h.PRESETS.length);
		h.PRESETS.forEach((p) => {
			assert(!ids.has(p.id), 'duplicate id ' + p.id); ids.add(p.id);
			assert(groups.includes(p.group), p.id + ' group');
			assert([ 'udp', 'tcp', 'both' ].includes(p.proto), p.id + ' proto');
			assert(!!p.remote !== !!p.either, p.id + ' needs exactly one of remote/either');
			const ports = h.parsePorts((p.remote || p.either).join(' '));
			assert(ports && (ports.length || p.custom), p.id + ' ports ' + (p.remote || p.either));
			// where the ports come from - or, not known yet, every UDP port to narrow with Ports…
			assert(p.group === 'any' || p.source || (p.unmeasured && p.wide && p.remote.join() === '1024-65535'), p.id + ' source');
			assert(h.presetSummary(p).length > 0);
		});
		assert(h.presetById(h.DEFAULT_PRESET).group === 'any');
		assert(h.PRESET_GROUPS.every((g) => h.PRESETS.some((p) => p.group === g[0])), 'no empty group');
		[ 'pc', 'fighting', 'mobile' ].forEach((g) => {
			const labels = h.PRESETS.filter((p) => p.group === g).map((p) => p.label.toLowerCase());
			assert.deepStrictEqual(labels, labels.slice().sort(), g + ' games A to Z');
		});
	});
	await check('new games: Marvel Rivals, Roblox, Rockstar Games, Battlefield, THE FINALS, Minecraft and more', () => {
		const P = (id) => h.presetById(id);
		assert.deepStrictEqual(P('roblox').remote, [ '49152-65535' ]);                  // Roblox support
		assert.deepStrictEqual(P('roblox_m').remote, [ '49152-65535' ]);
		assert(P('roblox').official && P('roblox').wide && P('roblox_m').group === 'mobile');
		assert.deepStrictEqual(P('gta').either, [ '6672', '61455-61458' ]);             // Rockstar, GTA Online & Red Dead Online
		assert.strictEqual(P('gta').burst, 0, 'peer-to-peer: a session is many players at once - never open for them');
		assert(/0 \(off\)/.test(h.burstAdvice(P('gta'))) && /Rockstar Games/.test(h.burstAdvice(P('gta'))));
		assert(/either side/.test(h.presetSummary(P('gta'))) && /Peer-to-peer/.test(h.presetSummary(P('gta'))));
		assert(P('gta').label === 'Rockstar Games' && /GTA Online and Red Dead Online/.test(h.presetSummary(P('gta'))), 'one filter for Rockstar\'s games');
		// Minecraft: Mojang's defaults - Java Edition TCP 25565, Bedrock Edition UDP 19132 (IPv6 19133)
		assert.deepStrictEqual(P('minecraft').remote, [ '19132-19133', '25565' ]);
		assert(P('minecraft').proto === 'both' && P('minecraft').official && h.needsPlatform(P('minecraft')));
		// THE FINALS: Embark publishes no match ports - PC and PlayStation as players' routers saw them, the rest every UDP port
		assert(!P('thefinals').unmeasured && P('thefinals').remote.join() === '1024-65535' && P('thefinals').group === 'pc');
		assert.deepStrictEqual(h.presetOn(P('thefinals'), 'pc').remote, [ '7200-7299', '7600-7699', '7800-7999', '21100-21199', '32800-32899', '33100-33199',
			'34800-34899', '41900-41999', '45000-45099', '46800-46899', '47700-47799', '48700-48799', '51700-51799', '58200-58299' ]);
		assert.deepStrictEqual(h.presetOn(P('thefinals'), 'ps').remote, [ '7000-7399', '7500-7999', '39900-39999', '52000-52099', '56300-56399' ]);
		// Dragon Ball Xenoverse 2 (peer-to-peer): PC and PlayStation as players' routers saw them, the rest every UDP port
		assert(!P('dbx2').unmeasured && P('dbx2').remote.join() === '1024-65535' && P('dbx2').burst === 0);
		assert.deepStrictEqual(h.presetOn(P('dbx2'), 'pc').remote, [ '3400-3499', '4100-4299', '27000-27199' ]);
		assert.deepStrictEqual(h.presetOn(P('dbx2'), 'ps').remote, [ '1900-2099', '3300-3499', '3600-3699', '8500-8599', '8700-8799', '9500-9599',
			'22700-22799', '23900-23999', '31500-31599', '32400-32499', '40800-40899', '43400-43499', '45400-45499', '47400-47499', '52200-52499',
			'54800-54899', '56200-56299', '57800-57899', '59400-59499', '60000-60099' ]);
		assert.deepStrictEqual(h.presetOn(P('dbx2'), 'switch').remote, [ '1024-65535' ], 'Xenoverse 2 on Switch not measured: every port');
		assert.deepStrictEqual(h.presetOn(P('thefinals'), 'xbox').remote, [ '1024-65535' ], 'THE FINALS on Xbox not measured: every port');
		assert.deepStrictEqual(P('r6').remote, [ '3074', '6015', '10000-10099' ]);
		assert(/reported by players/.test(h.presetSummary(P('r6'))));
		// fighting games: peer-to-peer, picked with the device type, never open for a burst of players
		assert.deepStrictEqual(h.PRESET_GROUPS.map((g) => g[0]), [ 'any', 'pc', 'fighting', 'mobile' ]);
		const fighting = h.PRESETS.filter((p) => p.group === 'fighting').map((p) => p.id);
		assert.deepStrictEqual(fighting, [ 'dbx2', 'dbsz', 'ggst', 'mk1', 'sf6', 'smash', 'tekken8' ]);
		fighting.forEach((id) => {
			const p = P(id);
			assert(h.needsPlatform(p) && p.burst === 0 && /Peer-to-peer/.test(h.presetSummary(p)), id);
			assert(id === 'sf6' || id === 'dbx2' || (p.unmeasured && p.remote.join() === '1024-65535' && /match ports not known yet/.test(h.presetSummary(p))), id);
		});
		assert.deepStrictEqual(P('sf6').either, [ '30840-30859', '30870-30879' ]);             // Capcom's ports, as players report them
		assert(/reported by players/.test(h.presetSummary(P('sf6'))) && /either side/.test(h.presetSummary(P('sf6'))));
		[ 'battlefield', 'eafc', 'pubg', 'arcraiders', 'dbd' ].forEach((id) => {
			const p = P(id);
			assert(p && p.group === 'pc' && h.needsPlatform(p), id);
			assert.deepStrictEqual(p.remote, [ '1024-65535' ], id + ': every UDP port until measured');
			assert(/match ports not known yet/.test(h.presetSummary(p)) && /Ports…/.test(h.presetSummary(p)), id + ' says so');
			assert(p.burst == null, id + ': general advice');
		});
	});
	await check('Marvel Rivals: its ports on a PC and on a PlayStation, filtered over TCP too, relays always blocked - in a new zone and with the game', () => {
		const p = h.presetById('marvelrivals'), ps = h.presetOn(p, 'ps'), pc = h.presetOn(p, 'pc');
		const TCP = [ '7700-7799', '8800-8899' ];
		assert.deepStrictEqual([ p.proto, p.remote, p.tcp, p.relays ], [ 'udp', [ '1024-65535' ], TCP, true ]);
		assert.deepStrictEqual([ ps.remote, ps.tcp, ps.relays, ps.wide ], [ [ '7700-7799', '9900-9999' ], TCP, true, false ]);
		assert.deepStrictEqual([ pc.remote, pc.tcp, pc.relays, pc.wide ], [ [ '5500-5599', '7700-7799', '9900-9999' ], TCP, true, false ]);
		assert.deepStrictEqual(h.presetOn(p, 'xbox').remote, [ '1024-65535' ]);
		[ p, ps, pc ].forEach((x) => assert(/over TCP too: 7700-7799, 8800-8899/.test(h.presetSummary(x)) && /relays are blocked: every server on a UDP port from 10000 on/.test(h.presetSummary(x)), h.presetSummary(x)));
		const u = fakeUci({ globals: { '.name': 'globals', '.type': 'globals', enabled: '0' } });
		const sid = h.createZone(u, { label: 'Marvel Rivals', device: '10.0.0.5', remotePorts: ps.remote, game: 'marvelrivals', platform: 'ps' });
		assert.deepStrictEqual([ u.secs[sid].tcp_port, u.secs[sid].block_relays, u.secs[sid].allow_ip ], [ TCP, '1', undefined ]);
		u.secs[sid].tcp_port.push('9000');
		h.setGameAllow(u, sid, 'marvelrivals', ps);
		assert.deepStrictEqual(u.secs[sid].tcp_port, [ '7700-7799', '8800-8899', '9000' ], 'the same game: what is set stays');
		h.setGameAllow(u, sid, 'marvelrivals', h.presetById('cod'));
		assert.deepStrictEqual([ u.secs[sid].tcp_port, u.secs[sid].block_relays, u.secs[sid].allow_ip ], [ undefined, undefined, [ '185.34.106.0/23' ] ], 'another game: both were the old one\'s');
		h.setGameAllow(u, sid, 'cod', p);
		assert.deepStrictEqual([ u.secs[sid].tcp_port, u.secs[sid].block_relays, 'allow_ip' in u.secs[sid] ], [ TCP, '1', false ]);
	});
	await check('preset ports match the published numbers', () => {
		const P = (id) => h.presetById(id);
		assert.deepStrictEqual(P('codm').remote, [ '7500-8000' ]);                     // Activision, CoD Mobile
		assert.deepStrictEqual(P('cod').either, [ '3074-3079' ]);                      // Activision, consoles/PC
		assert.deepStrictEqual(P('valorant').remote, [ '7000-8000', '8180-8181' ]);    // Riot
		assert.deepStrictEqual(P('lol').remote, [ '5000-5500' ]);                      // Riot
		assert.deepStrictEqual(P('rocketleague').remote, [ '7000-9000' ]);             // Psyonix
		assert.deepStrictEqual(P('apex').remote, [ '1024-65535' ]);                   // matches seen on 10200/10600, pings on 270xx
		assert.deepStrictEqual(P('any_udp').remote, [ '1024-65535' ]);
		assert(h.PRESETS.filter((p) => p.group === 'mobile').length >= 6);
		assert(/community|reported/.test(h.presetSummary(P('pubgm'))), 'community presets say so');
		assert(/published by Activision/.test(h.presetSummary(P('codm'))));
	});
	await check('open for server tests: per-game recommendation, custom preset', () => {
		const P = (id) => h.presetById(id);
		// device types: PC & console games are picked with one; some have their own ports on each
		assert.deepStrictEqual(h.PLATFORMS.map(function(x) { return x[0]; }), [ 'pc', 'ps', 'xbox', 'switch' ]);
		assert.deepStrictEqual(h.PLATFORMS.filter(function(x) { return x[2]; }).map(function(x) { return x[1]; }), [ 'PlayStation', 'Xbox', 'Nintendo Switch' ], 'the consoles');
		assert(h.needsPlatform(P('cod')) && h.needsPlatform(P('fortnite')) && !h.needsPlatform(P('any_udp')) && !h.needsPlatform(P('codm')));
		assert.deepStrictEqual(h.presetOn(P('fortnite'), 'ps').remote, [ '9000-9199', '10100-10199', '15000-15199', '22200-22299', '36300-36399', '37500-37599', '39900-39999', '41700-41799', '42100-42199', '48200-48299', '51100-51199', '53700-53799', '56100-56199' ]);
		assert.deepStrictEqual(h.presetOn(P('fortnite'), 'pc').remote, [ '9000-9199', '10500-10599', '15000-15199', '22200-22299', '30300-30399', '32900-32999', '35000-35099', '36800-36899', '39200-39299', '45100-45199' ]);
		assert.deepStrictEqual(h.presetOn(P('apex'), 'pc').remote, [ '7700-7799', '8100-8199', '9000-9099', '10000-10599', '10700-10899', '15000-15099', '22200-22299', '27000-27199', '49000-49099' ]);
		assert.deepStrictEqual(h.presetOn(P('apex'), 'ps').remote, [ '1000-1099', '1900-1999', '3000-3199', '7700-7799', '8100-8199', '10000-10999', '27000-27199', '27500-27599', '34100-34199' ]);
		assert.deepStrictEqual(h.presetOn(P('apex'), 'xbox').remote, [ '1024-65535' ], 'Xbox not measured: every port');
		assert.deepStrictEqual(h.presetOn(P('overwatch'), 'ps').remote, [ '26500-26599' ], 'Overwatch on PlayStation: as measured');
		assert(!h.presetOn(P('overwatch'), 'ps').wide && /PlayStation/.test(h.presetOn(P('overwatch'), 'ps').source), 'and said so');
		[ 'pc', 'xbox', 'switch' ].forEach((t) => assert.deepStrictEqual(h.presetOn(P('overwatch'), t).remote, [ '3478-3479', '5060', '5062', '6250', '12000-64000' ], 'Overwatch elsewhere: Blizzard\'s ports'));
		assert.deepStrictEqual(h.presetOn(P('apex'), 'switch').remote, [ '1024-65535' ], 'Nintendo Switch not measured: every port');
		assert.deepStrictEqual(h.presetOn(P('cod'), 'ps').either, [ '3074-3079' ], 'same ports on every device type');
		assert(!h.presetOn(P('fortnite'), 'ps').wide && P('fortnite').wide, 'presetOn does not change the preset itself');
		assert.strictEqual(P('apex').burst, 2, 'Apex Legends needs 2 or more');
		assert.strictEqual(P('cod').burst, 0, 'Call of Duty stays off');
		assert.strictEqual(P('codm').burst, 0);
		assert(/Apex Legends: 2 or more/.test(h.burstAdvice(P('apex'))));
		assert(/Call of Duty.*0 \(off\)/.test(h.burstAdvice(P('cod'))));
		assert(/Apex Legends and Fortnite need 2 or more.*Call of Duty should stay at 0/.test(h.burstAdvice(null)), 'unknown game: general advice');
		assert.strictEqual(P('fortnite').burst, 2, 'Fortnite: 2 by default');
		assert.strictEqual(P('fortnite_m').burst, 2, 'Fortnite (mobile): 2 by default');
		assert(/Fortnite: 2 or more/.test(h.burstAdvice(P('fortnite'))));
		assert.strictEqual(P('any_udp').name, 'Any game', 'Any game has a name like the others');
		assert(P('custom') && P('custom').custom && P('custom').group === 'any');
	});
	await check('Any mobile game: TCP 443 + the mobile games\' TCP ports, gentle start', () => {
		const m = h.presetById('any_mobile');
		assert(m && m.group === 'any' && m.proto === 'tcp', 'TCP preset in "Any game"');
		assert(m.remote.includes('443'), 'port 443');
		[ '65010', '65050' ].forEach((p) => assert(m.remote.includes(p), 'CoD Mobile lobby/chat ' + p));   // Activision
		[ '30000-30999', '9330-9340', '10001-10094', '17500', '39003' ].forEach((p) => assert(m.remote.includes(p), p));
		assert(!m.remote.includes('80'), 'plain HTTP left out');
		assert(h.parsePorts(m.remote.join(' ')).length === m.remote.length, 'all ports valid');
		assert.strictEqual(m.mode, 'enforce', 'Enforce, not Strict: apps keep working until a server is located');
		assert.strictEqual(m.burst, 0);
		assert(/TCP 443/.test(h.presetSummary(m)) && /won't load/.test(h.presetSummary(m)), 'says what it does to apps');
	});
	await check('device: MAC or IP', () => {
		[ 'aa:bb:cc:dd:ee:ff', 'AA-BB-CC-DD-EE-FF', '192.168.1.5', 'fd00::5' ].forEach((d) => assert(h.validDevice(d), d));
		[ 'aa:bb:cc:dd:ee', 'phone', 'aa:bb:cc:dd:ee:fg' ].forEach((d) => assert(!h.validDevice(d), d));
		[ '2001:db8::1', '::1', 'fe80::1/64', '1:2:3:4:5:6:7:8', '::ffff:192.168.1.1', '2001:db8::/32' ].forEach((d) => assert(h.validDevice(d), d));
		[ '1:2:3:4:5:6:7', '1:2:3:4:5:6:7:8:9', '1::2::3', '12345::1', ':1:2:3:4:5:6:7', '1:2:3:4:5:6:7:' ].forEach((d) => assert(!h.validDevice(d), d));
		assert(h.isMac('AA-bb-CC-dd-EE-ff') && !h.isMac('fd00::1'));
	});
	await check('port parsing', () => {
		assert.deepStrictEqual(h.parsePorts('3074, 30000-45000 9000'), [ '3074', '30000-45000', '9000' ]);
		assert.deepStrictEqual(h.parsePorts(''), []);
		assert.strictEqual(h.parsePorts('0'), null);
		assert.strictEqual(h.parsePorts('70000'), null);
		assert.strictEqual(h.parsePorts('500-100'), null);
		assert.strictEqual(h.parsePorts('abc'), null);
	});
	await check('versions compared part by part (1.10.0 is newer than 1.9.2)', () => {
		assert(h.newerVersion('1.1.0', '1.0.0') && h.newerVersion('1.10.0', '1.9.2') && h.newerVersion('2.0', '1.99.99'));
		assert(h.newerVersion('1.1.1', '1.1') && !h.newerVersion('1.1', '1.1.0') && !h.newerVersion('1.0.0', '1.0.0'));
		assert(!h.newerVersion('1.0.9', '1.1.0') && !h.newerVersion('', '1.0.0'));
	});
	await check('a zone\'s ports as ranges: in them or not, and how many ports they cover', () => {
		assert.deepStrictEqual(h.portRanges([ '10000-10499', '3074' ]), [ [ 10000, 10499 ], [ 3074, 3074 ] ]);
		assert.deepStrictEqual(h.portRanges('7700-7799 10000-10199,27000'), [ [ 7700, 7799 ], [ 10000, 10199 ], [ 27000, 27000 ] ], 'one string too');
		assert.deepStrictEqual(h.portRanges([ '0', '500-100', 'abc', '70000', '' ]), [], 'bad entries left out');
		assert.deepStrictEqual(h.portRanges(undefined), []);
		const r = h.portRanges([ '10200-10299', '27000-27099' ]);
		assert(h.inRanges(10200, r) && h.inRanges(10299, r) && h.inRanges(27054, r));
		assert(!h.inRanges(10199, r) && !h.inRanges(10300, r) && !h.inRanges(30000, r));
		assert.strictEqual(h.rangesSize(h.portRanges([ '1024-65535' ])), 64512);
		assert.strictEqual(h.rangesSize(h.portRanges([ '100-199', '150-249', '300' ])), 151, 'overlaps counted once');
		const ps = h.presetOn(h.presetById('apex'), 'ps').remote;
		assert(h.rangesSize(h.portRanges(ps)) <= 20000, 'Apex Legends on PlayStation: a narrow set of ports');
		assert(h.rangesSize(h.portRanges(h.presetById('any_udp').remote)) > 20000 && h.rangesSize(h.portRanges(h.presetById('fortnite').remote)) > 20000,
			'Any game and Fortnite (Xbox, mobile): wide ranges');
	});
	await check('zone section names are safe and unique', () => {
		assert.strictEqual(h.sectionName('Call of Duty: MW', []), 'call_of_duty_mw');
		assert.strictEqual(h.sectionName('2042 Battlefield', []), 'zone_2042_battlefield');
		assert.strictEqual(h.sectionName('!!!', []), 'zone');
		assert.strictEqual(h.sectionName('Halo', [ 'halo', 'halo_2' ]), 'halo_3');
		assert(/^[a-z][a-z0-9_]{0,40}$/.test(h.sectionName('x'.repeat(100), [])));
	});

	// minimal uci changeset mock
	function fakeUci(initial) {
		const secs = initial;
		return {
			sections: (c, t) => Object.keys(secs).filter((n) => !t || secs[n]['.type'] === t).map((n) => secs[n]),
			add: (c, t, n) => { secs[n] = { '.name': n, '.type': t }; return n; },
			set: (c, s, o, val) => { secs[s][o] = val; },
			unset: (c, s, o) => { delete secs[s][o]; },
			get: (c, s, o) => (secs[s] ? (o ? secs[s][o] : secs[s]) : null),
			secs
		};
	}
	await check('createZone stages a monitor-mode zone and switches LobbyFence on', () => {
		const u = fakeUci({ globals: { '.name': 'globals', '.type': 'globals', enabled: '0' } });
		const sid = h.createZone(u, { label: 'My Shooter', device: '192.168.1.50', proto: 'udp', remotePorts: [ '3074' ] });
		assert.strictEqual(sid, 'my_shooter');
		const z = u.secs[sid];
		assert.strictEqual(z['.type'], 'zone');
		assert.strictEqual(z.mode, 'enforce');
		assert.strictEqual(z.strict, '1', 'strict by default');
		assert.strictEqual(z.enabled, '1');
		assert.deepStrictEqual(z.device, [ '192.168.1.50' ]);
		assert.deepStrictEqual(z.remote_port, [ '3074' ]);
		assert(!('local_port' in z));
		assert.strictEqual(u.secs.globals.enabled, '1');
		assert.strictEqual(h.createZone(u, { label: 'My Shooter', device: '10.0.0.2' }), 'my_shooter_2');
	});
	await check('createZone stores MAC devices and either-side ports', () => {
		const u = fakeUci({ globals: { '.name': 'globals', '.type': 'globals', enabled: '0' } });
		const sid = h.createZone(u, { label: 'Call of Duty', device: 'AA-BB-CC-DD-EE-01', proto: 'udp', remotePorts: [], eitherPorts: [ '3074-3079' ] });
		assert.deepStrictEqual(u.secs[sid].device, [ 'aa:bb:cc:dd:ee:01' ]);
		assert.deepStrictEqual(u.secs[sid].port, [ '3074-3079' ]);
		assert(!('remote_port' in u.secs[sid]));
	});
	await check('device types: each device\'s type, each type\'s ports - a type on ports of its own only where they differ', () => {
		const P = (id) => h.presetById(id);
		const sec = { device: [ '192.168.1.10', 'aa:bb:cc:dd:ee:01', '192.168.1.30' ], platform: 'pc',
			device_type: [ 'aa:bb:cc:dd:ee:01=ps', '192.168.1.99=xbox', 'junk' ], remote_port: [ '7700-7799' ], remote_port_ps: [ '1000-1099' ] };
		assert.deepStrictEqual(h.zoneDevices(sec), [ { dev: '192.168.1.10', type: 'pc' }, { dev: 'aa:bb:cc:dd:ee:01', type: 'ps' }, { dev: '192.168.1.30', type: 'pc' } ],
			'own type, else the zone\'s; entries for devices not in the zone ignored');
		assert.deepStrictEqual(h.zoneTypes(sec), [ 'pc', 'ps' ]);
		assert.deepStrictEqual(h.zoneDevices({ device: '10.0.0.1' }), [ { dev: '10.0.0.1', type: '' } ], 'no type known');
		assert.deepStrictEqual(h.zoneDevices({ device: [ '10.0.0.1' ], device_type: [ '10.0.0.1=toaster' ] }), [ { dev: '10.0.0.1', type: '' } ], 'unknown types left out');
		assert.deepStrictEqual(h.typePorts(sec, 'ps'), { either: false, list: [ '1000-1099' ], own: true });
		assert.deepStrictEqual(h.typePorts(sec, 'pc'), { either: false, list: [ '7700-7799' ], own: false }, 'the zone\'s type: the zone\'s ports');
		assert.deepStrictEqual(h.typePorts(sec, 'xbox'), { either: false, list: [ '7700-7799' ], own: false }, 'a type without its own: the zone\'s');
		assert.deepStrictEqual(h.typePorts({ port: [ '3074-3079' ] }, ''), { either: true, list: [ '3074-3079' ], own: false }, 'either-side ports');
		assert.deepStrictEqual(h.presetPorts(P('apex'), 'ps').list, h.presetOn(P('apex'), 'ps').remote);
		assert(h.presetPorts(P('cod'), 'xbox').either && h.samePorts(h.presetPorts(P('cod'), 'pc'), h.presetPorts(P('cod'), 'ps')), 'CoD: the same on every type');
		assert(!h.samePorts(h.presetPorts(P('apex'), 'pc'), h.presetPorts(P('apex'), 'ps')), 'Apex Legends: other ports on each');
		// staging: the first device's type is the zone's, another type gets ports of its own where they differ
		const u = fakeUci({ z: { '.name': 'z', '.type': 'zone', device: [ '10.0.0.1' ], platform: 'xbox', remote_port: [ '1024-65535' ],
			remote_port_switch: [ '1-2' ], device_type: [ 'gone=ps' ] } });
		h.setZoneDevices(u, 'z', [ { dev: '10.0.0.1', type: 'pc' }, { dev: '10.0.0.2', type: 'ps' }, { dev: '10.0.0.3', type: 'ps' }, { dev: '10.0.0.4', type: 'xbox' } ],
			{ pc: h.presetPorts(P('apex'), 'pc'), ps: h.presetPorts(P('apex'), 'ps'), xbox: h.presetPorts(P('apex'), 'pc') }, true);
		const z = u.secs.z;
		assert.deepStrictEqual(z.device, [ '10.0.0.1', '10.0.0.2', '10.0.0.3', '10.0.0.4' ]);
		assert.strictEqual(z.platform, 'pc');
		assert.deepStrictEqual(z.device_type, [ '10.0.0.2=ps', '10.0.0.3=ps', '10.0.0.4=xbox' ]);
		assert.deepStrictEqual(z.remote_port, h.presetOn(P('apex'), 'pc').remote);
		assert.deepStrictEqual(z.remote_port_ps, h.presetOn(P('apex'), 'ps').remote);
		assert(!('remote_port_xbox' in z), 'the same ports as the zone\'s: none of its own');
		assert(!('remote_port_switch' in z), 'a type no longer in use: its ports go');
		// one type left: no device types, no ports of a type's own
		h.setZoneDevices(u, 'z', [ { dev: '10.0.0.2', type: 'ps' } ], { ps: h.presetPorts(P('apex'), 'ps') }, true);
		assert.strictEqual(z.platform, 'ps');
		assert(!('device_type' in z) && !('remote_port_ps' in z));
		assert.deepStrictEqual(z.remote_port, h.presetOn(P('apex'), 'ps').remote);
		// a game that is not a PC & console game: no types at all
		h.setZoneDevices(u, 'z', [ { dev: '10.0.0.2', type: '' }, { dev: '10.0.0.5', type: '' } ], {}, false);
		assert(!('platform' in z) && !('device_type' in z));
		assert.deepStrictEqual(z.device, [ '10.0.0.2', '10.0.0.5' ]);
		assert.deepStrictEqual(z.remote_port, h.presetOn(P('apex'), 'ps').remote, 'the zone\'s ports stay');
		// either-side ports of its own
		const v = fakeUci({ y: { '.name': 'y', '.type': 'zone', device: [ 'a' ], port: [ '3074' ] } });
		h.setZoneDevices(v, 'y', [ { dev: 'a', type: 'pc' }, { dev: 'b', type: 'switch' } ], { pc: { either: true, list: [ '3074' ] }, switch: { either: true, list: [ '9000' ] } }, true);
		assert.deepStrictEqual(v.secs.y.port, [ '3074' ]);
		assert.deepStrictEqual(v.secs.y.port_switch, [ '9000' ]);
		assert(!('remote_port' in v.secs.y) && !('remote_port_switch' in v.secs.y));
	});
	await check('the ports each device type is filtered on: as the router has them - the game\'s only for a type the zone has no device of yet', () => {
		const apex = h.presetById('apex'), cod = h.presetById('cod'), PS = h.presetOn(apex, 'ps').remote;
		const sec = { device: [ '10.0.0.1', '10.0.0.2' ], platform: 'pc', device_type: [ '10.0.0.2=ps' ], remote_port: [ '7700-7799' ], remote_port_ps: [ '1000-1099' ] };
		assert.deepStrictEqual(h.zoneTypePorts(sec, apex, 'pc'), { either: false, list: [ '7700-7799' ] }, 'the zone\'s type: the zone\'s ports');
		assert.deepStrictEqual(h.zoneTypePorts(sec, apex, 'ps'), { either: false, list: [ '1000-1099' ] }, 'a type on ports of its own: those');
		assert.deepStrictEqual(h.zoneTypePorts(sec, apex, 'xbox'), { either: false, list: [ '1024-65535' ] }, 'a type not in the zone yet: the game\'s ports on it');
		assert.deepStrictEqual(h.zoneTypePorts(sec, apex, ''), { either: false, list: [ '7700-7799' ] }, 'no type: the zone\'s');
		// a PlayStation without ports of its own shares the zone's (the router filters it on those)
		const shared = { device: [ '10.0.0.1', '10.0.0.2' ], platform: 'pc', device_type: [ '10.0.0.2=ps' ], remote_port: [ '7700-7799' ] };
		assert.deepStrictEqual(h.zoneTypePorts(shared, apex, 'ps'), { either: false, list: [ '7700-7799' ] }, 'a type in the zone without its own: the zone\'s, not the game\'s');
		// one device, its type changed in Devices… before saving: the game's ports on the new type
		const one = { device: [ '10.0.0.1' ], platform: 'pc', remote_port: [ '7700-7799' ] };
		assert.deepStrictEqual(h.zoneTypePorts(one, apex, 'ps', 'ps').list, PS);
		// a zone from before device types (no type named): its ports are for the first device's type
		const old = { device: [ '10.0.0.1' ], remote_port: [ '7700-7799' ] };
		assert.deepStrictEqual(h.zoneTypePorts(old, apex, 'ps', 'ps').list, [ '7700-7799' ]);
		assert.deepStrictEqual(h.zoneTypePorts(old, apex, 'xbox', 'ps').list, [ '1024-65535' ]);
		// a game with the same ports on every type: always the zone's
		const c = { device: [ '10.0.0.1' ], platform: 'pc', port: [ '3074-3079' ] };
		assert.deepStrictEqual(h.zoneTypePorts(c, cod, 'ps'), { either: true, list: [ '3074-3079' ] });
		assert.deepStrictEqual(h.zoneTypePorts(c, null, 'ps'), { either: true, list: [ '3074-3079' ] }, 'no preset known');
		assert.strictEqual(h.portsText({ either: false, list: [ '1000-1099', '3000' ] }), 'Server ports: 1000-1099, 3000');
		assert.strictEqual(h.portsText({ either: true, list: [ '3074-3079' ] }), 'Ports (either side): 3074-3079');
		assert.strictEqual(h.portsText({ either: false, list: [] }), 'Server ports: none');
	});
	await check('Call of Duty: its matchmaking service (Demonware) always allowed - with the game, gone with it, the zone\'s own entries kept', () => {
		const DW = '185.34.106.0/23';
		assert.deepStrictEqual(h.presetById('cod').allow, [ DW ]);
		assert(/Demonware/.test(h.presetSummary(h.presetById('cod'))), 'the game\'s summary says so');
		const u = fakeUci({ globals: { '.name': 'globals', '.type': 'globals', enabled: '0' } });
		const sid = h.createZone(u, { label: 'Call of Duty', device: '10.0.0.5', eitherPorts: [ '3074-3079' ], game: 'cod' });
		assert.deepStrictEqual(u.secs[sid].allow_ip, [ DW ], 'a new Call of Duty zone');
		const other = h.createZone(u, { label: 'Apex', device: '10.0.0.6', game: 'apex' });
		assert(!('allow_ip' in u.secs[other]), 'not for other games');
		u.secs[sid].allow_ip = [ '185.34.107.128', DW, '9.9.9.9' ];
		h.setGameAllow(u, sid, 'cod', h.presetById('cod'));
		assert.deepStrictEqual(u.secs[sid].allow_ip, [ '185.34.107.128', DW, '9.9.9.9' ], 'the same game again: nothing twice');
		h.setGameAllow(u, sid, 'cod', h.presetOn(h.presetById('apex'), 'ps'));
		assert.deepStrictEqual(u.secs[sid].allow_ip, [ '185.34.107.128', '9.9.9.9' ], 'another game: the service goes, the zone\'s own entries stay');
		h.setGameAllow(u, sid, 'apex', h.presetById('cod'));
		assert.deepStrictEqual(u.secs[sid].allow_ip, [ '185.34.107.128', '9.9.9.9', DW ], 'Call of Duty again (an older zone: Change... next to Game)');
		u.secs[other].allow_ip = [ DW ];
		h.setGameAllow(u, other, 'cod', h.presetById('apex'));
		assert(!('allow_ip' in u.secs[other]), 'an emptied list is removed');
	});
	await check('editing ports for the same game keeps a removed matchmaking exception off', () => {
		const u = fakeUci({}), cod = h.presetById('cod');
		const sid = h.createZone(u, { label: 'CoD', device: '10.0.0.5', game: 'cod' });
		u.unset('lobbyfence', sid, 'allow_ip');
		h.setGameAllow(u, sid, 'cod', cod);
		assert(!('allow_ip' in u.secs[sid]), 'an empty list stays empty');
		u.secs[sid].allow_ip = [ '9.9.9.9' ];
		h.setGameAllow(u, sid, 'cod', h.presetOn(cod, 'ps'));
		assert.deepStrictEqual(u.secs[sid].allow_ip, [ '9.9.9.9' ]);
	});
	await check('createZone honours an explicit monitor mode', () => {
		const u = fakeUci({});
		const sid = h.createZone(u, { label: 'x', device: '10.0.0.9', mode: 'monitor', strict: false });
		assert.strictEqual(u.secs[sid].mode, 'monitor');
		assert.strictEqual(u.secs[sid].strict, '0');
	});
	await check('createZone recreates a missing globals section', () => {
		const u = fakeUci({});
		h.createZone(u, { label: 'a', device: '10.0.0.2' });
		assert.strictEqual(u.secs.globals.enabled, '1');
	});

	await check('live classification follows the circles', () => {
		const ctx = { zone: 'z', circles: { z: [ { lat: 50.11, lon: 8.68, r: 800 } ] }, countries: [ 'US' ] };
		assert.strictEqual(v.classify.call(ctx, { lat: 48.86, lon: 2.35, cc: 'FR' }), 'in');
		assert.strictEqual(v.classify.call(ctx, { lat: 40.71, lon: -74, cc: 'US' }), 'in');
		assert.strictEqual(v.classify.call(ctx, { lat: 35.68, lon: 139.7, cc: 'JP' }), 'out');
		assert.strictEqual(v.classify.call({ zone: 'z', circles: { z: [] }, countries: [] }, { lat: 0, lon: 0, cc: 'XX' }), 'out', 'no region: nothing inside');
		assert.strictEqual(v.classify.call(ctx, { lat: null, lon: null, cc: '' }), 'unknown');
	});
	await check('distance outside the nearest circle', () => {
		const ctx = { zone: 'z', circles: { z: [ { lat: 50.11, lon: 8.68, r: 800 }, { lat: 40.71, lon: -74, r: 100 } ] } };
		const km = v.kmOutside.call(ctx, { lat: 41.9, lon: -87.6 });      // Chicago: ~1145 km from NYC
		assert(km > 1000 && km < 1100, km);
		assert.strictEqual(v.kmOutside.call({ zone: 'z', circles: { z: [] } }, { lat: 0, lon: 0 }), null);
	});
	await check('server dots are grouped per location and state', () => {
		const ctx = {
			zone: 'z', circles: { z: [ { lat: 50.11, lon: 8.68, r: 800 } ] }, polygons: { z: [] }, countries: [], rules: { allow: [], block: [] },
			classify: v.classify, classifyFast: v.classifyFast, beginClassify: v.beginClassify, endClassify: v.endClassify, effective: v.effective, ruleFor: v.ruleFor,
			visibleServers: v.visibleServers, inRange: v.inRange, routerNow: v.routerNow, range: 'all',
			activeSet: v.activeSet, activeWindow: v.activeWindow, rateSet: v.rateSet, isActive: v.isActive,
			servers: h.parseServers('1.1.1.1 in 50.11 8.68 DE 1\n1.1.1.2 in 50.11 8.68 DE 1\n2.2.2.2 out 40.7 -74 US 1\n3.3.3.3 pending - - -- 1\n')
		};
		const f = v.serverFeatures.call(ctx);
		assert.strictEqual(f.length, 2);
		const de = f.find((x) => x.properties.cc === 'DE');
		assert.deepStrictEqual([ de.properties.count, de.properties.state, de.properties.ips ], [ 2, 'in', '1.1.1.1 1.1.1.2' ]);
		assert.deepStrictEqual(de.geometry.coordinates, [ 8.68, 50.11 ]);
	});
	const sample = {
		version: 8, center: [ 1, 2 ], zoom: 3, bearing: 10, pitch: 5, sources: {},
		layers: [
			{ id: 'background', type: 'background', paint: { 'background-color': '#fff' } },
			{ id: 'water', type: 'fill', paint: { 'fill-color': '#abc', 'fill-pattern': 'x' } },
			{ id: 'highway_major', type: 'line', paint: { 'line-color': [ 'interpolate', [ 'linear' ], [ 'zoom' ], 5, '#fff', 10, '#eee' ], 'line-width': 2 } },
			{ id: 'boundary_country', type: 'line', paint: { 'line-color': '#999' } },
			{ id: 'building', type: 'fill', paint: { 'fill-color': '#ddd', 'fill-outline-color': '#ccc' } },
			{ id: 'place_city', type: 'symbol', layout: { 'text-field': '{name}' }, paint: { 'text-color': '#333' } },
			{ id: 'water_name', type: 'symbol', layout: { 'text-field': '{name}' } }
		]
	};
	await check('a pan can reuse cached vector parents without fetching tiles or changing normal lookups', () => {
		const added = [];
		const vector = {
			_source: { type: 'vector' },
			_outOfViewCache: { has: (id) => id !== 'uncached' },
			getTile(id) { return id === 'in-view' ? 'active' : undefined; },
			_addTile(id) { added.push(id); return 'cached'; },
			_updateRetainedTiles(id) {
				if (id === 'error') throw new Error('interrupted');
				return this.getTile(id);
			}
		};
		const raster = { ...vector, _source: { type: 'raster' } };
		const regions = { ...vector, _source: { type: 'geojson' } };
		const old = { ...vector, _outOfViewCache: null };
		const map = { style: { tileManagers: { vector, raster, regions, old } } };
		const get = vector.getTile, retain = vector._updateRetainedTiles;
		h.useCachedMapTiles({});
		h.useCachedMapTiles(map);
		const wrapped = vector._updateRetainedTiles;
		h.useCachedMapTiles(map);
		assert.strictEqual(vector._updateRetainedTiles, wrapped);
		for (const tm of [raster, regions, old]) assert.strictEqual(tm._updateRetainedTiles, retain);
		assert.strictEqual(vector.getTile('parent'), undefined);
		assert.strictEqual(vector._updateRetainedTiles('in-view'), 'active');
		assert.strictEqual(vector._updateRetainedTiles('uncached'), undefined);
		assert.strictEqual(vector._updateRetainedTiles('parent'), 'cached');
		assert.strictEqual(vector.getTile, get);
		assert.deepStrictEqual(added, ['parent']);
		assert.throws(() => vector._updateRetainedTiles('error'), /interrupted/);
		assert.strictEqual(vector.getTile, get);
	});
	await check('new themes start on the globe without clamping a polar view to flat-map limits', () => {
		for (const theme of [ 'light', 'winter', 'satellite' ]) {
			for (const baseStyle of [ sample, null ]) {
				const ctx = Object.assign(Object.create(v), { theme: () => h.THEMES[theme], baseStyle, globe: true });
				assert.deepStrictEqual(v.styleFor.call(ctx).projection, { type: 'globe' });
				ctx.globe = false;
				assert.strictEqual(v.styleFor.call(ctx).projection, undefined);
			}
		}
		assert.strictEqual(sample.projection, undefined);
	});
	await check('a constant-size globe keeps satellite and vector detail through polar turns', () => {
		for (const lat of [ 0, 44, 76, 83, -83 ]) {
			const zoom = 2 + Math.log2(Math.cos(lat * Math.PI / 180));
			const map = {
				getProjection: () => ({ type: 'globe' }), getCenter: () => ({ lat }), getZoom: () => zoom,
				coveringTiles: (options) => [ Math.round(zoom + Math.log2(512 / options.tileSize)) ]
			};
			for (const type of [ 'raster', 'vector' ]) {
				const nominal = Math.max(0, type === 'raster' ? Math.round(zoom + 1) : Math.floor(zoom));
				const ids = [ nominal ];
				h.globeOverview(map, { type, maxzoom: 14 }, ids, nominal);
				assert.deepStrictEqual(ids, [ type === 'raster' ? 3 : 2 ], type + ' at latitude ' + lat);
			}
		}
	});
	await check('globe correction is bounded and skips flat, hidden and close-up sources', () => {
		const map = {
			getProjection: () => ({ type: 'globe' }), getCenter: () => ({ lat: 85 }), getZoom: () => 2,
			coveringTiles: (o) => [ o.maxzoom, 'outside' ]
		};
		const source = { type: 'raster', maxzoom: 14, hasTile: (id) => id !== 'outside' };
		const ids = [ 3 ];
		h.globeOverview(map, source, ids, 3);
		assert.deepStrictEqual(ids, [ 4 ]);
		map.coveringTiles = () => { throw new Error('unexpected tile lookup'); };
		assert.strictEqual(h.globeOverview(map, source, ids, 5), false);
		assert.strictEqual(h.globeOverview(map, source, [], 0), false);
		map.getProjection = () => ({ type: 'mercator' });
		assert.strictEqual(h.globeOverview(map, source, ids, 2), false);
	});
	await check('satellite globe borrows cached detail and a world fallback only when needed', () => {
		const added = [], sat = {
			_source: { type: 'raster', minzoom: 0, maxzoom: 14 },
			_outOfViewCache: { has: (id) => id.overscaledZ === 2 },
			getTile() {}, _addTile(id) { added.push(id.overscaledZ); return id; },
			_updateRetainedTiles() { for (const z of [ 2, 1, 0 ]) this.getTile({ overscaledZ: z }); }
		};
		const hd = { ...sat }, lookup = sat.getTile, original = sat._updateRetainedTiles;
		const map = { style: { tileManagers: { satellite: sat, 'satellite-hd': hd } },
			getProjection: () => ({ type: 'globe' }), getCenter: () => ({ lat: 0 }), getZoom: () => 2,
			coveringTiles() { throw new Error('already at the right level'); }
		};
		h.useCachedMapTiles(map);
		sat._updateRetainedTiles([ 3 ], 3);
		assert.deepStrictEqual(added, [ 2, 0 ]);
		assert.strictEqual(sat.getTile, lookup);
		assert.strictEqual(hd._updateRetainedTiles, original);
		map.getProjection = () => ({ type: 'mercator' });
		sat._updateRetainedTiles([ 3 ], 3);
		assert.deepStrictEqual(added, [ 2, 0 ]);
	});
	await check('Midnight recolours the basemap by role and keeps the camera', () => {
		const m = h.THEMES.midnight.map, out = h.themedStyle(sample, h.THEMES.midnight);
		const by = (id) => out.layers.find((l) => l.id === id).paint;
		assert.strictEqual(by('background')['background-color'], m.land);
		assert.strictEqual(by('water')['fill-color'], m.water);
		assert(!('fill-pattern' in by('water')));
		assert.strictEqual(by('highway_major')['line-color'], m.road);
		assert.strictEqual(by('highway_major')['line-width'], 2);
		assert.strictEqual(by('boundary_country')['line-color'], m.border);
		assert.strictEqual(by('building')['fill-outline-color'], m.building);
		assert.strictEqual(by('place_city')['text-color'], m.label);
		assert.strictEqual(by('water_name')['text-color'], m.waterLabel);
		// thin letters: an edge in their own colour (they were a pale mix with the map behind them); bold ones keep the rim
		assert.deepStrictEqual([ by('water_name')['text-halo-color'], by('water_name')['text-halo-width'] ], [ m.waterLabel, 0.3 ]);
		assert.deepStrictEqual([ by('place_city')['text-halo-color'], by('place_city')['text-halo-width'] ], [ m.label, 0.2 ]);
		const bold = (id) => { const l = h.themedStyle({ version: 8, sources: {}, layers: [ { id, type: 'symbol', layout: { 'text-field': '{name}', 'text-font': [ 'Noto Sans Bold' ] },
			paint: { 'text-halo-width': 1 } } ] }, h.THEMES.midnight).layers[0].paint; return [ l['text-color'], l['text-halo-color'], l['text-halo-width'] ]; };
		assert.deepStrictEqual(bold('label_country_1'), [ m.label, m.halo, 1.5 ]);
		assert.deepStrictEqual(bold('lf-label-continent'), [ m.label, m.halo, 1.5 ]);
		assert.deepStrictEqual(bold('label_city_capital'), [ m.label, m.label, 0.05 ], 'capitals not weaker than the towns around them');
		[ 'center', 'zoom', 'bearing', 'pitch' ].forEach((k) => assert(!(k in out), k));
		assert.strictEqual(sample.layers[0].paint['background-color'], '#fff', 'input untouched');
	});
	await check('Light keeps the original colours; its pale sea, river and path names are darker', () => {
		const sm = JSON.parse(JSON.stringify(sample));
		sm.layers.push({ id: 'waterway_line_label', type: 'symbol', layout: { 'text-field': '{name}', 'text-font': [ 'Noto Sans Italic' ] }, paint: { 'text-color': 'hsl(0,0%,66%)' } },
			{ id: 'highway-name-path', type: 'symbol', layout: { 'text-field': '{name}', 'text-font': [ 'Noto Sans Regular' ] }, paint: { 'text-color': 'hsl(30,0%,62%)' } },
			{ id: 'label_country_1', type: 'symbol', layout: { 'text-field': '{name}', 'text-font': [ 'Noto Sans Bold' ] }, paint: { 'text-color': '#000', 'text-halo-color': '#fff', 'text-halo-width': 1 } },
			{ id: 'label_city_capital', type: 'symbol', layout: { 'text-field': '{name}', 'text-font': [ 'Noto Sans Bold' ] }, paint: { 'text-color': '#000', 'text-halo-color': '#fff', 'text-halo-width': 1 } },
			{ id: 'highway-shield-us-interstate', type: 'symbol', layout: { 'text-field': '{ref}', 'icon-image': 'x' } });
		const out = h.themedStyle(sm, h.THEMES.light), by = (id) => out.layers.find((l) => l.id === id).paint, n = h.THEMES.light.names;
		assert.deepStrictEqual(out.layers.filter((l) => l.type !== 'symbol'), sm.layers.filter((l) => l.type !== 'symbol'));
		assert(!('center' in out));
		assert.strictEqual(by('place_city')['text-color'], '#333');
		assert.strictEqual(by('place_city')['text-halo-color'], '#333');
		[ 'water_name', 'waterway_line_label' ].forEach((id) => assert.strictEqual(by(id)['text-color'], n.water, id));
		assert.strictEqual(by('highway-name-path')['text-color'], n.path);
		assert.deepStrictEqual(by('label_country_1'), { 'text-color': '#000', 'text-halo-color': '#fff', 'text-halo-width': 1 });
		assert.deepStrictEqual(by('label_city_capital'), { 'text-color': '#000', 'text-halo-color': '#000', 'text-halo-width': 0.05 });
		assert(!Object.keys(by('highway-shield-us-interstate') || {}).length, 'road signs as they are');
	});
	await check('road signs: the number dark on the white sign in every style (in the names\' light colour the signs were blank)', () => {
		[ 'highway-shield-non-us', 'highway-shield-us-interstate', 'road_shield_us' ].forEach((id) => {
			const base = { version: 8, sources: {}, layers: [ { id, type: 'symbol', layout: { 'text-field': '{ref}', 'icon-image': 'road_3', 'text-font': [ 'Noto Sans Regular' ] } } ] };
			h.THEME_ORDER.filter((k) => h.THEMES[k].map).forEach((k) => {
				const l = h.themedStyle(base, h.THEMES[k]).layers.find((x) => x.id === id);
				assert.strictEqual(l.paint['text-color'], '#17181b', k);
				assert(!l.paint['text-halo-width'] && !l.paint['text-halo-color'], k + ' no rim');
				assert(!('text-transform' in l.layout) && !('text-letter-spacing' in l.layout), k + ': fits its sign');
			});
		});
	});
	await check('no ice fills in any theme (Antarctica the same at every zoom)', () => {
		const ice = JSON.parse(JSON.stringify(sample));
		ice.layers.splice(2, 0,
			{ id: 'landcover_ice_shelf', type: 'fill', 'source-layer': 'landcover', maxzoom: 8, paint: { 'fill-color': '#fafafa', 'fill-opacity': 0.7 } },
			{ id: 'landcover_glacier', type: 'fill', 'source-layer': 'landcover', maxzoom: 8, paint: { 'fill-color': '#fafafa' } },
			{ id: 'landcover_wood', type: 'fill', 'source-layer': 'landcover', paint: { 'fill-color': '#dce0dc' } });
		[ 'midnight', 'light', 'winter' ].forEach((t) => {
			const ids = h.themedStyle(ice, h.THEMES[t]).layers.map((l) => l.id);
			assert(!ids.includes('landcover_ice_shelf') && !ids.includes('landcover_glacier'), t + ': ' + ids);
			assert(ids.includes('landcover_wood') && ids.includes('water'), t + ': the rest kept');
		});
		assert.strictEqual(ice.layers.length, sample.layers.length + 3, 'input untouched');
	});
	await check('every theme is complete', () => {
		assert(h.THEMES[h.DEFAULT_THEME] && h.DEFAULT_THEME === 'midnight');
		h.THEME_ORDER.forEach((k) => {
			const t = h.THEMES[k];
			[ 'bg', 'panel', 'border', 'text', 'muted', 'btn', 'hover', 'accent', 'accent-text' ].forEach((u) => assert(/^#[0-9a-f]{6}$/.test(t.ui[u]), k + ' ui ' + u));
			[ 'circle', 'allowed', 'blocked', 'unknown' ].forEach((o) => assert(/^#[0-9a-f]{6}$/.test(t.overlay[o]), k + ' overlay ' + o));
			if (t.map) [ 'land', 'water', 'landuse', 'road', 'building', 'border', 'label', 'waterLabel', 'halo' ].forEach((r) => assert(/^#[0-9a-f]{6}$/.test(t.map[r]), k + ' map ' + r));
		});
	});
	await check('raster fallback is themed too', () => {
		const r = h.rasterStyle(h.THEMES.midnight);
		assert.strictEqual(r.layers[0].paint['raster-saturation'], -1);
		assert(r.layers[0].paint['raster-brightness-min'] > r.layers[0].paint['raster-brightness-max'], 'inverted for a dark map');
		assert.deepStrictEqual(h.rasterStyle(h.THEMES.light).layers[0].paint, {});
	});
	await check('flags, times, escaping', () => {
		assert.strictEqual(h.flag('US'), '\u{1F1FA}\u{1F1F8}');
		assert.strictEqual(h.flag('--'), '');
		assert.strictEqual(h.ago(1000, 1030), 'just now');
		assert.strictEqual(h.ago(1000, 1000 + 7200), '2 h ago');
		assert.strictEqual(h.ago(1000, 1000 + 86400 * 3), '3 days ago');
		assert.strictEqual(h.ago(0, 5), 'never');
	});
	await check('ringBounds', () => {
		const b = h.ringBounds(h.circleShape({ lat: 0, lon: 0, r: 111.2 }, 64).rings[0]);
		assert(Math.abs(b[0][0] + 1) < 0.01 && Math.abs(b[1][1] - 1) < 0.01, JSON.stringify(b));
	});
	await check('circleBounds: the circle, the whole width when it is wider than the world', () => {
		const b = h.circleBounds({ lat: 0, lon: 0, r: 111.2 });
		assert(Math.abs(b[0][0] + 1) < 0.01 && Math.abs(b[1][1] - 1) < 0.01, JSON.stringify(b));
		const w = h.circleBounds({ lat: 40, lon: 0, r: 18000 });
		assert(w[0][0] === -180 && w[1][0] === 180 && w[1][1] === h.WORLD_BOUNDS[1][1], JSON.stringify(w));
	});
	await check('handleSave writes circles and unsets empty lists', async () => {
		const calls = [];
		const ctx = { dirty: { a: true, b: true }, circles: { a: [ { lat: 1, lon: 2, r: 3 } ], b: [] }, polygons: { a: [], b: [ [ [ 1, 1 ], [ 2, 1 ], [ 2, 2 ] ] ] } };
		const u = { set: (...a) => calls.push([ 'set' ].concat(a)), unset: (...a) => calls.push([ 'unset' ].concat(a)),
			get: () => ({}), save: () => Promise.resolve('saved'), changes: () => Promise.resolve(waiting) };
		let waiting = {};
		const m2 = loadView('map.js', Object.assign({}, stubs, { uci: u }));
		ctx.writeRegions = m2.writeRegions; ctx.saveUci = m2.saveUci; ctx.updateNotice = () => {};
		assert.strictEqual(await m2.handleSave.call(ctx), 'saved');
		await new Promise((r) => setTimeout(r, 0));
		assert.strictEqual(ctx.pendingApply, false, 'nothing waits on the router');
		assert.deepStrictEqual(calls, [
			[ 'set', 'lobbyfence', 'a', 'circle', [ '1.0000,2.0000,3' ] ], [ 'unset', 'lobbyfence', 'a', 'polygon' ],
			[ 'unset', 'lobbyfence', 'b', 'circle' ], [ 'set', 'lobbyfence', 'b', 'polygon', [ '1.0000,1.0000;1.0000,2.0000;2.0000,2.0000' ] ]
		]);
		assert.deepStrictEqual(ctx.dirty, {});
		// "Save" without Apply: what is saved still waits for Save & Apply
		waiting = { lobbyfence: [ [ 'set', 'a', 'mode', 'strict' ] ] };
		await m2.handleSave.call(ctx);
		await new Promise((r) => setTimeout(r, 0));
		assert.strictEqual(ctx.pendingApply, true, 'the router has changes that are not applied');
	});

	await check('every edit is saved (staged) right away, once per burst of edits', async () => {
		let saves = 0;
		global.window.setTimeout = setTimeout; global.window.clearTimeout = clearTimeout;
		const calls = [];
		const u = { set: (...a) => calls.push(a), unset: (...a) => calls.push(a), get: () => ({}), save: () => { saves++; return Promise.resolve(); } };
		const m3 = loadView('map.js', Object.assign({}, stubs, { uci: u, ui: { addNotification() {}, changes: { init() {} } } }));
		const ctx = Object.assign(Object.create(m3), { zone: 'z', dirty: {}, circles: { z: [] }, polygons: { z: [] },
			updateNotice() {}, drawRegions() {} });
		ctx.circles.z.push({ lat: 1, lon: 2, r: 3 }); ctx.regionsChanged();
		ctx.circles.z[0].r = 9; ctx.regionsChanged();
		assert.strictEqual(saves, 0, 'debounced');
		await new Promise((r) => setTimeout(r, 500));
		await ctx.saveChain;
		assert.strictEqual(saves, 1, 'one save for two quick edits');
		assert.deepStrictEqual(calls[0], [ 'lobbyfence', 'z', 'circle', [ '1.0000,2.0000,9' ] ]);
		assert.strictEqual(ctx.pendingApply, true);
		assert.strictEqual(ctx.saving, false);
	});
	await check('Satellite replaces Slate; satellite style keeps only borders and place names', () => {
		assert.deepStrictEqual(h.THEME_ORDER, [ 'winter', 'midnight', 'satellite', 'light', 'galaxy', 'spiral', 'nebula', 'antarctica', 'cyberpunk', 'storm', 'arcade', 'pirate', 'terminal' ]);
		assert.deepStrictEqual(Object.keys(h.THEMES).sort(), h.THEME_ORDER.slice().sort(), 'every one of them in the list');
		assert(!h.THEMES.sonar && !h.THEMES.neon, 'Sonar and Neon left out');
		assert(!h.THEMES.blood, 'Blood theme removed');
		assert(!h.THEMES.slate);
		const base = { version: 8, glyphs: 'g', sources: { openmaptiles: { type: 'vector' } }, layers: [
			{ id: 'background', type: 'background' }, { id: 'water', type: 'fill' }, { id: 'highway_major', type: 'line' },
			{ id: 'boundary_country', type: 'line', paint: {} }, { id: 'place_city', type: 'symbol', layout: { 'icon-image': 'x' } },
			{ id: 'road_label', type: 'symbol' }, { id: 'poi_label', type: 'symbol' } ] };
		const st = h.satelliteStyle(base);
		assert.deepStrictEqual(st.layers.map((l) => l.id), [ 'satellite', 'satellite-hd', 'lf-polar-fade', 'lf-side-fade', 'boundary_country', 'place_city' ]);
		// the photo's top edge (85 N) fading into the sea past it - beside the panel the room above the world was a dark
		// fallback blue and the photo ended in a hard line under it (a user's recording)
		const fade = st.layers[2], strips = st.sources['lf-polar'].data.features;
		assert(fade.type === 'fill' && fade.paint['fill-color'] === h.THEMES.satellite.sea && fade.paint['fill-antialias'] === false, 'fade in the sea colour, no lines between strips');
		assert(strips.length === 12 && strips.every((f, i) => i === 0 || f.properties.a < strips[i - 1].properties.a), 'strips, more of the sea towards the edge');
		assert(strips[0].properties.a > 0.98 && strips[11].properties.a < 0.02, 'all but solid at the edge, nothing at its foot');
		const lats = strips.map((f) => f.geometry.coordinates[0].map((c) => c[1]));
		assert(Math.abs(Math.max(...lats[0]) - 85.0511) < 0.001 && Math.abs(Math.min(...lats[11]) - 84.4) < 0.001, 'from 84.4 N (open sea all round) to the edge');
		assert(lats.every((l, i) => i === 0 || Math.abs(Math.max(...l) - Math.min(...lats[i - 1])) < 1e-9), 'strips edge to edge');
		assert(strips.every((f) => { const lo = f.geometry.coordinates[0].map((c) => c[0]); return Math.min(...lo) === -180 && Math.max(...lo) === 180; }), 'all the way round');
		assert(/World_Imagery/.test(st.sources['satellite-hd'].tiles[0]) && st.sources['satellite-hd'].maxzoom >= 19 && /Esri/.test(st.sources['satellite-hd'].attribution),
			'sharp imagery when zoomed in');
		assert(st.layers[1].minzoom <= 10 && st.layers[0].maxzoom > st.layers[1].minzoom, 'the two imageries overlap, no gap');
		assert(/eox\.at/.test(st.sources.satellite.tiles[0]) && /Copernicus/.test(st.sources.satellite.attribution));
		const city = st.layers.find((l) => l.id === 'place_city');
		assert.strictEqual(city.paint['text-color'], '#ffffff');
		assert(!('icon-image' in city.layout));
		assert.deepStrictEqual(h.satelliteStyle(null).layers.map((l) => l.id), [ 'satellite', 'satellite-hd', 'lf-polar-fade', 'lf-side-fade' ], 'works without the vector style');
		// the photo's sides (180 degrees) fading into the sea, for a map with sea at its sides: off until there is some
		const side = st.layers.find((l) => l.id === 'lf-side-fade'), bars = st.sources['lf-sides'].data.features;
		assert(side.layout.visibility === 'none' && side.paint['fill-color'] === h.THEMES.satellite.sea && side.paint['fill-antialias'] === false && side.maxzoom === 10);
		const west = bars.filter((f) => f.geometry.coordinates[0][0][0] < 0), east = bars.filter((f) => f.geometry.coordinates[0][0][0] > 0);
		[ west, east ].forEach((l, n) => {
			const lo = l.map((f) => f.geometry.coordinates[0].map((c) => Math.abs(c[0])));
			assert(l.length >= 12 && Math.max(...lo[0]) === 180 && Math.abs(Math.min(...lo[l.length - 1]) - 175) < 1e-6, 'the last 5 degrees');
			assert(lo.every((v, i) => i === 0 || Math.max(...v) === Math.min(...lo[i - 1])), 'strips edge to edge');
			assert(l.every((f, i) => i === 0 || f.properties.a < l[i - 1].properties.a) && l[0].properties.a > 0.98 && l[l.length - 1].properties.a < 0.02, 'from the sea to the photo');
		});
	});
	await check('Satellite keeps the village, other place and river names supplied by Positron', () => {
		const layers = [ 'label_village', 'label_other', 'waterway_line_label', 'highway-name-major', 'poi' ].map((id, i) => ({
			id, type: 'symbol', 'source-layer': [ 'place', 'place', 'waterway', 'transportation_name', 'poi' ][i],
			minzoom: 9, layout: { 'text-field': '{name}', 'icon-image': 'dot' }
		}));
		const st = h.satelliteStyle({ sources: {}, layers });
		assert.deepStrictEqual(st.layers.slice(4).map((l) => l.id), layers.slice(0, 3).map((l) => l.id));
		assert(st.layers.slice(4).every((l) => l.minzoom === 9 && !l.layout['icon-image']));
		assert.strictEqual(layers[0].layout['icon-image'], 'dot');
	});
	await check('names whose second line the map\'s type can\'t draw (Canadian syllabics): the first line alone', () => {
		const pos = [ 'case', [ 'has', 'name:nonlatin' ], [ 'concat', [ 'get', 'name:latin' ], '\n', [ 'get', 'name:nonlatin' ] ], [ 'coalesce', [ 'get', 'name_en' ], [ 'get', 'name' ] ] ];
		const step = [ 'step', [ 'zoom' ], [ 'get', 'name_en' ], 3, pos ], plain = [ 'get', 'name' ];
		const st = h.drawableNames({ layers: [ { id: 'a', type: 'symbol', layout: { 'text-field': pos } }, { id: 'b', type: 'symbol', layout: { 'text-field': step } },
			{ id: 'c', type: 'symbol', layout: { 'text-field': plain } }, { id: 'd', type: 'symbol' }, { id: 'e', type: 'line' }, { id: 'f', type: 'symbol', layout: { 'text-field': '{name}' } } ] });
		const tf = st.layers[0].layout['text-field'];
		assert(tf[0] === 'case' && tf[3] === pos && JSON.stringify(tf[2]) === '["get","name:latin"]');
		assert(st.layers[1].layout['text-field'] === step && st.layers[2].layout['text-field'] === plain && st.layers[5].layout['text-field'] === '{name}');
		// the same comparison MapLibre makes (code by code): syllabics yes, every other script no
		const cut = (t) => t >= tf[1][2][2] && t < tf[1][3][2];
		assert.deepStrictEqual([ tf[1][2][0], tf[1][3][0], tf[1][1] ], [ '>=', '<', [ 'has', 'name:latin' ] ]);
		assert(cut('\u1472\u158f\u1585 - - \'') && cut('\u1403\u1583\u14d7\u1403\u1466'));
		assert(![ '\u041c\u043e\u0441\u043a\u0432\u0430', '\u4e1c\u4eac', '\u12a2\u1275', '\u0645\u0635\u0631', '\u10e1\u10d0', '\u17a0', '\uc11c\uc6b8', '' ].some(cut));
	});
	await check('Satellite: the sea names too; every name in the bold type with a strong dark rim', () => {
		const layer = (id, font, src) => ({ id, type: 'symbol', 'source-layer': src, layout: { 'text-field': '{name}', 'text-font': [ font ] }, paint: { 'text-halo-width': 1 } });
		const base = { sources: {}, layers: [ layer('waterway_line_label', 'Noto Sans Italic', 'waterway'), layer('water_name_point_label', 'Noto Sans Italic', 'water_name'),
			layer('water_name_line_label', 'Noto Sans Italic', 'water_name'), layer('poi_r1', 'Noto Sans Regular', 'poi'), layer('poi-level-1', 'Noto Sans Regular', 'poi'),
			layer('label_city', 'Noto Sans Regular', 'place'), layer('label_country_1', 'Noto Sans Bold', 'place') ] };
		const st = h.satelliteStyle(base), names = st.layers.slice(4);
		// ("point" has "poi" in it: the sea names were left out with the points of interest)
		assert.deepStrictEqual(names.map((l) => l.id), [ 'waterway_line_label', 'water_name_point_label', 'water_name_line_label', 'label_city', 'label_country_1' ]);
		names.forEach((l) => {
			assert.deepStrictEqual(l.layout['text-font'], [ 'Noto Sans Bold' ], l.id);
			assert(l.paint['text-halo-width'] >= 2 && /^rgba\(0,0,0,0\.9/.test(l.paint['text-halo-color']), l.id);
			assert.strictEqual(l.paint['text-color'], /water/.test(l.id) ? '#bcd6ff' : '#ffffff', l.id);
		});
		assert.deepStrictEqual(base.layers[0].layout['text-font'], [ 'Noto Sans Italic' ], 'input untouched');
		// a basemap without a bold type: as it is
		assert.deepStrictEqual(h.satelliteStyle({ sources: {}, layers: [ base.layers[5] ] }).layers[4].layout['text-font'], [ 'Noto Sans Regular' ]);
	});
	await check('Antarctica gets a label in the theme\'s country-label style; Fit includes it', () => {
		const base = { version: 8, glyphs: 'g', sources: {}, layers: [
			{ id: 'place_country_major', type: 'symbol', layout: { 'text-font': [ 'Noto Sans Bold' ] }, paint: { 'text-color': '#abc' } } ] };
		const st = h.addExtraLabels(JSON.parse(JSON.stringify(base)));
		const l = st.layers.find((x) => x.id === 'lf-label-continent');
		assert(l && l.paint['text-color'] === '#abc' && l.layout['text-font'][0] === 'Noto Sans Bold');
		assert.strictEqual(st.sources['lf-labels'].data.features[0].properties.name, 'Antarctica');
		assert.strictEqual(h.addExtraLabels({ version: 8, sources: {}, layers: [] }).layers.length, 0, 'no fonts -> no label');
		const lat = st.sources['lf-labels'].data.features[0].geometry.coordinates[1];
		assert(lat > h.WORLD_BOUNDS[0][1] && lat < -60, 'label inside the Fit view');
	});
	await check('names close to the map\'s sides are written towards its middle (the panel hid the end of OCEANIA)', () => {
		const sym = (id, layout, extra) => Object.assign({ id, type: 'symbol', layout: Object.assign({ 'text-field': '{name}' }, layout) }, extra);
		const st = h.edgeNames({ layers: [ sym('place', {}), sym('own', { 'text-anchor': 'bottom' }), sym('dot', { 'icon-image': 'x' }), sym('river', { 'symbol-placement': 'line' }),
			sym('village', {}, { minzoom: 9 }), { id: 'land', type: 'fill' }, sym('moved', { 'text-offset': [ 0, 1 ] }) ] });
		assert(!('text-offset' in st.layers[1].layout) && st.layers[1].layout['text-anchor'] === 'bottom', 'a layer with its own place for the name: as it is');
		[ 2, 3, 4 ].forEach((i) => assert(!('text-anchor' in st.layers[i].layout) && !('text-offset' in st.layers[i].layout), st.layers[i].id));
		assert.deepStrictEqual(st.layers[6].layout['text-offset'], [ 0, 1 ]);
		// what MapLibre makes of it: at a zoom, for a name at a place
		let name = null;
		const val = (e, z, lon, lat) => {
			if (!Array.isArray(e)) return e;
			if (e[0] === 'literal') return e[1];
			if (e[0] === '==') return e[1][0] === 'get' && e[1][1] === 'name_en' && name === e[2];
			if (e[0] === 'within') return inRing(e[1].coordinates[0], lon, lat);
			if (e[0] === 'case') { for (let i = 1; i < e.length - 1; i += 2) if (val(e[i], z, lon, lat)) return val(e[i + 1], z, lon, lat); return val(e[e.length - 1], z, lon, lat); }
			if (e[0] === 'step') { let v = e[2]; for (let i = 3; i < e.length; i += 2) if (z >= e[i]) v = e[i + 1]; return val(v, z, lon, lat); }
			throw new Error(e[0]);
		};
		const o = st.layers[0].layout, at = (z, lon, lat) => [ val(o['text-anchor'], z, lon, lat), val(o['text-offset'], z, lon, lat)[0] ].join(' ');
		assert.strictEqual(at(1, 174, -16), 'right 0', 'Oceania'); assert.strictEqual(at(2, 178, -17.8), 'right 0', 'Fiji'); assert.strictEqual(at(1, -175, 58), 'left 0', 'the Bering Sea');
		assert.strictEqual(at(1, 172.8, -41.5), 'center -0.7', 'New Zealand: a bit'); assert.strictEqual(at(0, 172.8, -41.5), 'right 0', '...far zoomed out: all the way'); assert.strictEqual(at(2, 172.8, -41.5), 'center 0');
		[ 0, 1, 2, 5 ].forEach((z) => [ [ 134, -25 ], [ 0, 51 ], [ -98, 39 ], [ -157, 21 ], [ 160, -40 ] ].forEach((q) => assert.strictEqual(at(z, q[0], q[1]), 'center 0', z + ' ' + q)));
		assert.strictEqual(at(4, 174, -16), 'center 0', 'zoomed in: as usual');
		// Baffin Bay's name: lower, amid the bay (the top edge of a wide map ran through it), and only that one
		const down = (z) => val(o['text-offset'], z, -66.2, 73.4)[1];
		assert.deepStrictEqual([ 1, 2, 3, 4, 6 ].map(down), [ 0, 0, 0, 0, 0 ], 'another name there');
		name = 'Baffin Bay';
		assert.deepStrictEqual([ 1, 2, 3, 4, 6 ].map(down), [ 1.6, 2.8, 2.8, 0, 0 ]);
		assert.strictEqual(at(2, -66.2, 73.4), 'center 0');
	});
	await check('Fit shows the whole world: Greenland\'s north and Antarctica', () => {
		assert(h.WORLD_BOUNDS[1][1] >= 83.6 && h.WORLD_BOUNDS[0][1] <= -75, JSON.stringify(h.WORLD_BOUNDS));
		assert(h.WORLD_BOUNDS[0][0] === -180 && h.WORLD_BOUNDS[1][0] === 180);
	});
	await check('States: state lines under the names, short names from the basemap\'s state points', () => {
		const base = { version: 8, glyphs: 'g', sources: { ne: { type: 'raster' }, openmaptiles: { type: 'vector' } }, layers: [
			{ id: 'background', type: 'background' }, { id: 'boundary_2', type: 'line', paint: {} },
			{ id: 'place_state', type: 'symbol', layout: { 'text-font': [ 'Noto Sans Regular' ] } },
			{ id: 'place_country_major', type: 'symbol', layout: { 'text-font': [ 'Noto Sans Bold' ] }, paint: {} } ] };
		const st = h.addStateLayers(JSON.parse(JSON.stringify(base)), h.THEMES.midnight, false);
		const ids = st.layers.map((l) => l.id);
		assert.deepStrictEqual(ids, [ 'background', 'boundary_2', 'lf-state-lines', 'place_state', 'place_country_major', 'lf-state-labels' ]);
		const line = st.layers[2], lab = st.layers[5];
		assert(line.source === 'openmaptiles' && line['source-layer'] === 'boundary' && JSON.stringify(line.filter).includes('"admin_level"],4'));
		assert(lab['source-layer'] === 'place' && lab.layout['text-font'][0] === 'Noto Sans Bold');
		assert.strictEqual(line.layout.visibility, 'none', 'off until switched on');
		assert.strictEqual(h.addStateLayers(JSON.parse(JSON.stringify(base)), h.THEMES.midnight, true).layers[5].layout.visibility, 'visible');
		const noNames = h.addStateLayers(JSON.parse(JSON.stringify(base)), h.THEMES.midnight, true, false).layers;
		assert.strictEqual(noNames[5].layout.visibility, 'none', 'Place names off: no short names');
		assert.strictEqual(noNames[2].layout.visibility, 'visible', '...the state lines still drawn');
		assert.strictEqual(line.paint['line-color'], h.THEMES.midnight.map.border);
		assert.strictEqual(h.addStateLayers(JSON.parse(JSON.stringify(base)), h.THEMES.light, true).layers[2].paint['line-color'], '#9aa1ab', 'Light: a grey of its own');
		// the short forms: by the set whose area the state is in, then its English name
		const text = lab.layout['text-field'];
		assert.strictEqual(text[0], 'case');
		const sets = [];
		for (let i = 1; i < text.length - 1; i += 2) sets.push([ text[i][1], text[i + 1] ]);
		const inPoly = (poly, lon, lat) => inRing(poly.coordinates[0], lon, lat);
		const abbr = (lon, lat, n) => { for (const [ area, m ] of sets) if (inPoly(area, lon, lat)) { for (let i = 2; i < m.length - 1; i += 2) if (m[i] === n) return m[i + 1]; return ''; } return ''; };
		assert.strictEqual(abbr(-77.6, 40.9, 'Pennsylvania'), 'PA'); assert.strictEqual(abbr(-71.8, 52, 'Québec'), 'QC');
		assert.strictEqual(abbr(-155.5, 19.8, 'Hawaii'), 'HI'); assert.strictEqual(abbr(-150, 64, 'Alaska'), 'AK'); assert.strictEqual(abbr(-66.5, 18.2, 'Puerto Rico'), 'PR');
		assert.strictEqual(abbr(146.9, -32.2, 'New South Wales'), 'NSW'); assert.strictEqual(abbr(-48.6, -22.3, 'São Paulo'), 'SP');
		assert.strictEqual(abbr(-64.5, -4, 'Amazonas'), 'AM', 'Brazil\'s Amazonas'); assert.strictEqual(abbr(-61.3, 2.1, 'Roraima'), 'RR');
		assert.strictEqual(abbr(-70.5, -9, 'Acre'), 'AC'); assert.strictEqual(abbr(-53.5, -29.5, 'Rio Grande do Sul'), 'RS');
		assert.strictEqual(abbr(-71.6, -1.4, 'Amazonas'), '', 'Colombia\'s Amazonas: none');
		assert.strictEqual(abbr(-65.8, 3.5, 'Amazonas'), '', 'Venezuela\'s Amazonas: none');
		assert.strictEqual(abbr(-56.1, -33.8, 'Florida'), '', 'Uruguay\'s Florida: none');
		assert.strictEqual(abbr(23.2, 43.4, 'Montana'), '', 'Bulgaria\'s Montana: none');
		assert.strictEqual(abbr(11.5, 48.8, 'Bavaria'), '');
		const us = [ 'AL','AK','AZ','AR','CA','CO','CT','DE','FL','GA','HI','ID','IL','IN','IA','KS','KY','LA','ME','MD','MA','MI','MN','MS','MO','MT','NE','NV','NH','NJ','NM','NY','NC','ND','OH','OK','OR','PA','RI','SC','SD','TN','TX','UT','VT','VA','WA','WV','WI','WY' ];
		const vals = Object.values(h.STATE_SETS[0].abbr);
		us.forEach((a) => assert(vals.includes(a), a));
		assert.strictEqual(Object.keys(h.STATE_SETS[2].abbr).length, 28, 'Brazil: 26 states and the Federal District (two spellings)');
		// no vector source (the raster fallback): nothing added
		assert.strictEqual(h.addStateLayers({ version: 8, sources: { osm: { type: 'raster' } }, layers: [] }, h.THEMES.midnight, true).layers.length, 0);
	});
	const placeStyle = (on, names) => {
		const src = { type: 'symbol', source: 'openmaptiles', 'source-layer': 'place',
			layout: { 'text-field': [ 'get', 'name' ], 'text-font': [ 'Noto Sans Regular' ] } };
		const st = { version: 8, glyphs: 'g', sources: { openmaptiles: { type: 'vector' } }, layers: [
			{ ...src, id: 'label_state', minzoom: 5, maxzoom: 8, filter: [ '==', [ 'get', 'class' ], 'state' ] },
			{ ...src, id: 'label_country_1', layout: { ...src.layout, 'text-field': [ 'case', [ 'has', 'name:latin' ], [ 'get', 'name:latin' ], [ 'get', 'name' ] ] } }
		] };
		return h.addStateLayers(h.addExtraLabels(st), h.THEMES.satellite, on, names);
	};
	await check('States retains unmatched names and provinces at the original regional zoom range', () => {
		const st = placeStyle(true, true), by = (id) => st.layers.find((l) => l.id === id);
		const normal = by('label_state'), full = by('lf-state-full');
		assert.strictEqual(normal.layout.visibility, 'none');
		assert.strictEqual(full.layout.visibility, 'visible');
		assert.deepStrictEqual([ full.minzoom, full.maxzoom ], [ 5, 8 ]);
		assert.deepStrictEqual(full.layout['text-field'], normal.layout['text-field']);
		assert.deepStrictEqual(normal.filter[2], [ 'literal', [ 'state', 'province' ] ]);
		assert.deepStrictEqual(full.filter, [ 'all', normal.filter, [ '!', by('lf-state-labels').filter ] ]);
	});
	await check('supplemental regions respect Place names, abbreviations and island zoom levels', () => {
		const st = placeStyle(false, true), points = st.sources['lf-labels'].data.features;
		const extra = (style) => style.layers.find((l) => l.id === 'lf-state-extra');
		assert.deepStrictEqual(points.filter((p) => p.properties.abbr).map((p) => p.properties.abbr).sort(), [ 'ACT', 'DC', 'HI', 'NT', 'PR' ]);
		assert.strictEqual(extra(st).maxzoom, 8);
		assert.deepStrictEqual(extra(st).layout['text-field'], [ 'get', 'name' ]);
		assert.deepStrictEqual(extra(placeStyle(true, true)).layout['text-field'], [ 'get', 'abbr' ]);
		assert(placeStyle(true, false).layers.filter((l) => /^lf-state-/.test(l.id) && l.type === 'symbol').every((l) => l.layout.visibility === 'none'));
	});
	await check('overview names prioritize countries and exclude duplicate continent labels', () => {
		const st = placeStyle(false, true), major = st.layers.find((l) => l.id === 'lf-label-continents');
		const country = st.layers.find((l) => l.id === 'label_country_1');
		assert(st.layers.indexOf(major) < st.layers.indexOf(country));
		assert.strictEqual(major.filter[2][2][1].length, 6);
		assert(!major.filter[2][2][1].includes('Antarctica'));
		assert.deepStrictEqual(country.layout['text-field'].slice(0, 2), [ 'step', [ 'zoom' ] ]);
		assert.strictEqual(country.layout['text-field'][4][0], 'case');
	});
	await check('names on the map stand out from land and sea in every style', () => {
		const lum = (hex) => { const c = [ 1, 3, 5 ].map((i) => { const v = parseInt(hex.substr(i, 2), 16) / 255; return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); }); return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]; };
		const ratio = (a, b) => { const x = lum(a), y = lum(b); return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05); };
		Object.keys(h.THEMES).forEach((k) => {
			const m = h.THEMES[k].map;
			if (!m) return;
			assert(ratio(m.label, m.land) >= 10 && ratio(m.label, m.water) >= 8, k + ' names');
			assert(ratio(m.waterLabel, m.water) >= (h.THEMES[k].dark ? 8 : 6.5), k + ' sea names ' + ratio(m.waterLabel, m.water).toFixed(2));
			// (and the seas quieter than the countries)
			assert(ratio(m.waterLabel, m.water) < ratio(m.label, m.water), k + ' seas louder than the countries');
			// what is right behind the letters is darker (lighter on the light map) than the land around them, never a glow
			assert(ratio(m.label, m.glow || m.halo) >= 7, k + ' halo');
		});
		const l = h.THEMES.light;
		assert(ratio(l.names.water, l.sea) >= 5 && ratio(l.names.path, '#f2f3f0') >= 5, 'Light: sea and path names');
	});
	await check('the panel\'s text stands out in every style: small print, warnings, errors, links, buttons', () => {
		const lum = (hex) => { const c = [ 1, 3, 5 ].map((i) => { const v = parseInt(hex.substr(i, 2), 16) / 255; return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); }); return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]; };
		const ratio = (a, b) => { const x = lum(a), y = lum(b); return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05); };
		const css = fs.readFileSync(path.join(VIEWS, 'map.js'), 'utf8');
		const usual = (k) => { const m = new RegExp('var\\(--lf-' + k + ',(#[0-9a-f]{6})\\)').exec(css); assert(m, 'the usual ' + k); return m[1]; };
		h.THEME_ORDER.forEach((k) => {
			const u = h.THEMES[k].ui;
			[ 'panel', 'bg' ].forEach((on) => {
				assert(ratio(u.text, u[on]) >= 7, k + ' text on ' + on);
				assert(ratio(u.muted, u[on]) >= 4.5, k + ' small print on ' + on + ' ' + ratio(u.muted, u[on]).toFixed(2));
				[ 'warn', 'bad', 'good' ].forEach((c) => assert(ratio(u[c] || usual(c), u[on]) >= 4.5, k + ' ' + c + ' on ' + on + ' ' + ratio(u[c] || usual(c), u[on]).toFixed(2)));
				assert(ratio(u.link || u.accent, u[on]) >= 4.5, k + ' links on ' + on);
			});
			assert(ratio(u.text, u.btn) >= 7 && ratio(u.text, u.hover) >= 7, k + ' buttons');
			assert(ratio(u['accent-text'], u.accent) >= 4.5, k + ' the pressed button ' + ratio(u['accent-text'], u.accent).toFixed(2));
			// Share ports…: tinted with the accent, more so when pointed at
			const tints = css.match(/lf-shareportsbtn[^']*background:color-mix\(in srgb,var\(--lf-accent\) (\d+)%,var\(--lf-btn\)\)/g).map((t) => +/background:[^)]*\) (\d+)%/.exec(t)[1] / 100);
			assert.strictEqual(tints.length, 2);
			tints.forEach((p) => {
				const on = '#' + [ 1, 3, 5 ].map((i) => Math.round(parseInt(u.accent.substr(i, 2), 16) * p + parseInt(u.btn.substr(i, 2), 16) * (1 - p)).toString(16).padStart(2, '0')).join('');
				assert(ratio(u.text, on) >= 4.5 && ratio(u.link || u.accent, on) >= 3, k + ' Share ports… at ' + p + ': text ' + ratio(u.text, on).toFixed(2) + ', icon ' + ratio(u.link || u.accent, on).toFixed(2));
			});
		});
	});
	await check('names at a readable size at every zoom, the basemap untouched', () => {
		const layer = (size, more) => ({ id: 'a', type: 'symbol', layout: Object.assign({ 'text-field': '{name}', 'text-size': size }, more) });
		const grow = [ 'interpolate', [ 'linear' ], [ 'zoom' ], 1, 9, 4, 17 ];
		assert.deepStrictEqual(h.readableLabels({ layers: [ layer(grow) ] }, 11, 1).layers[0].layout['text-size'], [ 'interpolate', [ 'linear' ], [ 'zoom' ], 1, 11, 4, 17 ]);
		assert.deepStrictEqual(grow, [ 'interpolate', [ 'linear' ], [ 'zoom' ], 1, 9, 4, 17 ]);
		assert.deepStrictEqual(h.readableLabels({ layers: [ layer([ 'step', [ 'zoom' ], 8, 5, 14 ]) ] }, 12, 1.5).layers[0].layout['text-size'], [ 'step', [ 'zoom' ], 12, 5, 21 ]);
		assert.strictEqual(h.readableLabels({ layers: [ layer(10) ] }, 12, 1).layers[0].layout['text-size'], 12);
		assert(!('text-size' in h.readableLabels({ layers: [ { id: 'i', type: 'symbol', layout: { 'icon-image': 'x' } } ] }, 12, 1).layers[0].layout));
		h.readableLabels({ layers: [ { id: 'l', type: 'line' }, { id: 's', type: 'symbol' } ] }, 12, 1);
		// what has little room keeps a smaller size: a road's number on its sign, a street's name, a state's short form;
		// seas and continents, spaced out, look a size larger as it is
		const size = (id, more) => h.readableSize(Object.assign(layer(10, more), { id }), 15, 1.12);
		assert.deepStrictEqual([ size('a'), size('a', { 'icon-image': 'us-interstate' }), size('a', { 'symbol-placement': 'line' }), size('lf-state-labels'), size('lf-state-extra'), size('a', { 'text-letter-spacing': 0.2 }) ],
			[ 15, 12, 13, 13, 13, 14 ]);
		assert.strictEqual(h.readableSize({ id: 'l', type: 'line', layout: {} }, 12, 1), null);
	});
	await check('the names grow with the map: 15 pixels where a 1440p screen shows the whole world, not 12', () => {
		assert.deepStrictEqual([ 128, 530, 830, 1195, 1319, 1739, 4000 ].map(h.nameSize), [ 11, 11, 12, 14, 15, 17, 18 ]);
		assert.deepStrictEqual([ 11, 12, 15, 18 ].map((n) => +h.nameGrow(n).toFixed(2)), [ 1, 1, 1.12, 1.24 ]);
		const base = { version: 8, sources: {}, layers: [ { id: 'a', type: 'symbol', layout: { 'text-field': '{name}', 'text-size': [ 'interpolate', [ 'linear' ], [ 'zoom' ], 1, 9, 4, 17 ], 'text-font': [ 'Noto Sans Bold' ] } } ] };
		const page = (w, H, more) => Object.assign(Object.create(v), { theme: () => h.THEMES.midnight, baseStyle: base, globe: false, fill: false, map: null, panelHidden: true, mapNode: { clientWidth: w, clientHeight: H } }, more);
		const at = (w, H, more) => page(w, H, more).styleFor().layers.find((l) => l.id === 'a').layout['text-size'];
		assert.deepStrictEqual([ [ 800, 440 ], [ 1868, 690 ], [ 2080, 989 ], [ 2508, 1092 ], [ 2560, 1440 ] ].map((q) => at(q[0], q[1])[4]), [ 11, 12, 14, 15, 17 ]);
		assert.deepStrictEqual(at(2508, 1092), [ 'interpolate', [ 'linear' ], [ 'zoom' ], 1, 15, 4, 19 ]);
		assert.strictEqual(at(2508, 1092, { fill: true })[4], 18, 'the world from side to side: larger still');
		// (the panel covers a part of the map: known before there is a map)
		const old = global.getComputedStyle; global.getComputedStyle = () => ({ position: 'absolute' });
		assert.strictEqual(page(2508, 1092, { panelHidden: false, panelNode: { offsetWidth: 470 } }).viewSize().W, 2028);
		global.getComputedStyle = old;
	});
	await check('...and again when the map has changed size, once it has settled: only then', async () => {
		const set = [], base = { version: 8, sources: {}, layers: [ { id: 'a', type: 'symbol', layout: { 'text-field': '{name}', 'text-size': 9, 'text-font': [ 'Noto Sans Bold' ] } }, { id: 'gone', type: 'symbol', layout: { 'text-field': 'x', 'text-size': 9 } } ] };
		const page = Object.assign(Object.create(v), { theme: () => h.THEMES.midnight, baseStyle: base, globe: false, fill: false, map: null, panelHidden: true, styleReady: true, mapNode: { clientWidth: 2508, clientHeight: 1092 } });
		page.styleFor();
		page.map = { getPadding: () => ({ right: 0 }), getLayer: (id) => id !== 'gone', setLayoutProperty: (id, k, x) => set.push([ id, k, x ]) };
		const settled = () => new Promise((r) => setTimeout(r, 330));
		page.sizeNames(); await settled(); assert.deepStrictEqual(set, [], 'the same size: nothing to do');
		page.mapNode = { clientWidth: 2560, clientHeight: 1440 }; page.sizeNames(); page.sizeNames(); page.sizeNames();
		assert.deepStrictEqual(set, [], 'not while it is still changing'); await settled(); assert.deepStrictEqual(set, [ [ 'a', 'text-size', 17 ] ]);
		page.mapNode = { clientWidth: 0, clientHeight: 0 }; page.sizeNames(); await settled(); assert.strictEqual(set.length, 1, 'a map out of sight: as it was');
	});
	await check('a country\'s name has more than one place, so France, Germany, Japan and Egypt are on the whole world\'s map', () => {
		const sym = (id, layout, extra) => Object.assign({ id, type: 'symbol', 'source-layer': 'place', layout: Object.assign({ 'text-field': '{name}' }, layout) }, extra);
		const st = h.edgeNames(h.countryPlaces({ layers: [ sym('label_country_1', {}), sym('label_city', {}), sym('country-own', { 'text-anchor': 'top' }), sym('country_flag', { 'icon-image': 'x' }), sym('country_line', {}, { 'source-layer': 'boundary' }) ] }));
		const o = st.layers.map((l) => l.layout);
		assert(!('text-anchor' in o[0]) && !('text-offset' in o[0]), 'one or the other, not both: ' + Object.keys(o[0]));
		[ 1, 2, 3, 4 ].forEach((i) => assert(!('text-variable-anchor-offset' in o[i]) && !('symbol-sort-key' in o[i]), st.layers[i].id));
		assert('text-anchor' in o[1], 'the others: beside the map\'s sides as before');
		// what MapLibre makes of it: at a zoom, for a country at a place
		const val = (e, z, iso, lon, lat) => {
			if (!Array.isArray(e)) return e;
			const go = (x) => val(x, z, iso, lon, lat);
			if (e[0] === 'literal') return e[1];
			if (e[0] === 'within') return inRing(e[1].coordinates[0], lon, lat);
			if (e[0] === 'case') { for (let i = 1; i < e.length - 1; i += 2) if (go(e[i])) return go(e[i + 1]); return go(e[e.length - 1]); }
			if (e[0] === 'match') { for (let i = 2; i < e.length - 1; i += 2) if ([].concat(e[i]).includes(iso)) return go(e[i + 1]); return go(e[e.length - 1]); }
			if (e[0] === 'step') { let x = e[2]; for (let i = 3; i < e.length; i += 2) if (z >= e[i]) x = e[i + 1]; return go(x); }
			throw new Error(e[0]);
		};
		const at = (z, iso, lon, lat) => val(o[0]['text-variable-anchor-offset'], z, iso, lon, lat), key = (iso) => val(o[0]['symbol-sort-key'], 1, iso);
		const ANCHORS = [ 'center', 'left', 'right', 'top', 'bottom' ], all = at(1, 'BR', -53, -10);
		assert.deepStrictEqual(all.slice(0, 6), [ 'center', [ 0, 0 ], 'top', [ 0, 0.3 ], 'bottom', [ 0, -0.3 ] ], 'its point first');
		for (const iso of [ 'BR', 'GB', 'FR', 'SA', 'PH', 'KR', 'JP', 'IT', 'EG', 'CL', 'VN', 'SE', undefined ])
			for (const z of [ 0, 1, 3 ]) {
				const l = at(z, iso, 10, 45);
				assert(l.length >= 6 && l.length % 2 === 0, iso + ' ' + l.length);
				// (pairs of a place and how far from the point, in the type's size: never far from it)
				for (let i = 0; i < l.length; i += 2) assert(ANCHORS.includes(l[i]) && l[i + 1].length === 2 && Math.abs(l[i + 1][0]) <= 1.4 && Math.abs(l[i + 1][1]) <= 1.8, iso + ' ' + JSON.stringify(l.slice(i, i + 2)));
			}
		// Britain's a bit up, France's and Saudi Arabia's a bit down: room for the name between them
		assert.deepStrictEqual([ at(1, 'GB', -3, 54)[0], at(1, 'FR', 2, 46)[0], at(1, 'SA', 42, 25)[0], at(1, 'DE', 10, 51)[0] ], [ 'bottom', 'top', 'top', 'center' ]);
		assert(at(1, 'EG', 29, 26).slice(-2)[0] === 'bottom' && at(1, 'JP', 139, 36).slice(-2)[0] === 'top');
		// near the map's sides towards its middle, zoomed in on its point alone
		assert.deepStrictEqual(at(1, 'FJ', 178, -17), [ 'right', [ 0, 0 ] ]); assert.deepStrictEqual(at(1, 'TO', -175, -20), [ 'left', [ 0, 0 ] ]);
		assert.deepStrictEqual(at(1, 'NZ', 172.8, -41.5).slice(0, 2), [ 'center', [ -0.7, 0 ] ]); assert.deepStrictEqual(at(0, 'NZ', 172.8, -41.5), [ 'right', [ 0, 0 ] ]);
		assert.deepStrictEqual([ at(4, 'JP', 139, 36), at(6, 'FJ', 178, -17) ], [ [ 'center', [ 0, 0 ] ], [ 'center', [ 0, 0 ] ] ]);
		assert.deepStrictEqual([ 'US', 'CN', 'DE', 'KE', 'JP', 'BE' ].map(key), [ 0, 0, 0, 1, 1, 2 ], 'who comes first when there is not enough room');
		assert(h.NAMES_FIRST.every((c) => !h.NAMES_LAST.includes(c)) && new Set(h.NAMES_FIRST.concat(h.NAMES_LAST)).size === h.NAMES_FIRST.length + h.NAMES_LAST.length);
	});
	await check('the map drawn twice as fine as a PC\'s screen, not on a phone, without a graphics chip or past what one should fill', () => {
		// (exactly twice or not at all: anything between - Borderless, 1.84 times - blurred the names)
		assert.deepStrictEqual([ [ 2508, 1092, 1 ], [ 1868, 690, 1 ], [ 2560, 1275, 1 ], [ 2560, 1440, 1 ] ].map((q) => h.drawRatio(q[0], q[1], q[2], false)), [ 2, 2, 2, 2 ]);
		assert.deepStrictEqual([ [ 3788, 1750, 1 ], [ 1996, 820, 1.25 ], [ 1868, 690, 1.1 ], [ 2508, 1092, 1.5 ], [ 1440, 800, 2 ], [ 390, 540, 3 ], [ 0, 0, 1 ] ].map((q) => h.drawRatio(q[0], q[1], q[2], false)), [ null, null, null, null, null, null, null ]);
		assert.strictEqual(h.drawRatio(2508, 1092, 1, true), null);
		const canvas = (name, unmasked) => ({ getContext: (t) => (t !== 'webgl2' ? null : { RENDERER: 1, getParameter: (k) => (k === 1 ? name : unmasked), getExtension: () => (unmasked ? { UNMASKED_RENDERER_WEBGL: 2 } : null) }) });
		assert.deepStrictEqual([ canvas('WebKit WebGL', 'ANGLE (NVIDIA, NVIDIA GeForce RTX 3070 Direct3D11)'), canvas('NVIDIA GeForce GTX 980, or similar'), canvas('WebKit WebGL', null),
			canvas('WebKit WebGL', 'ANGLE (Google, Vulkan 1.3.0 (SwiftShader Device (Subzero)), SwiftShader driver)'), canvas('llvmpipe, or similar'), canvas('WebKit WebGL', 'ANGLE (Microsoft, Microsoft Basic Render Driver Direct3D11)'),
			{ getContext: () => null } ].map(h.softwareGl), [ false, false, false, true, true, true, true ]);
		// set when it changes, taken back when it no longer fits (null: MapLibre's own); a new resolution is a new
		// size to MapLibre, and calls it again from inside
		const set = [], page = Object.assign(Object.create(v), { slowGl: false, mapNode: { clientWidth: 2508, clientHeight: 1092 } });
		page.map = { getCanvas: () => ({ getContext: () => null }), setPixelRatio: (r) => { set.push(r); page.sharpen(); } };
		page.sharpen(); page.sharpen(); page.mapNode = { clientWidth: 3788, clientHeight: 1750 }; page.sharpen(); page.sharpen();
		assert.deepStrictEqual(set, [ 2, null ]);
		page.fineRatio = undefined; page.sharpen(); assert.deepStrictEqual(set, [ 2, null ], 'the screen\'s own from the start: nothing to set');
		// a frame's time: the best of three, with the graphics chip done
		const told = [], times = [ 0, 70, 100, 130, 200, 245 ], real = global.performance;
		const map = { redraw: () => told.push('draw'), getCanvas: () => ({ getContext: () => ({ RGBA: 1, UNSIGNED_BYTE: 2, readPixels: () => told.push('read') }) }) };
		Object.defineProperty(global.window, 'performance', { value: { now: () => times.shift() }, configurable: true });
		try { assert.strictEqual(h.frameTime(map), 30); } finally { Object.defineProperty(global.window, 'performance', { value: real, configurable: true }); }
		assert.deepStrictEqual(told, [ 'draw', 'read', 'draw', 'read', 'draw', 'read' ]);
	});
	await check('the names\' edges half as wide, once for each pixel of the screen: MapLibre\'s programs changed, and its own where that does not work', () => {
		const text = 'uniform bool u_is_text;in vec2 v_data0;\n#define EDGE_GAMMA 0.105/u_device_pixel_ratio\nvoid main() {vec2 tex=v_data0.xy;float dist=texture(u_texture,tex).a;}';
		const one = h.crispText(text, 1), two = h.crispText(text, 2);
		assert.strictEqual(one, text.replace('0.105/', '0.050/'));
		assert(two.includes('#define EDGE_GAMMA 0.100/u_device_pixel_ratio\n') && /tex=v_data0\.xy;if \(u_is_text\) \{vec2 lf_to=\(floor\(gl_FragCoord\.xy\/2\.0\)\+0\.5\)\*2\.0-gl_FragCoord\.xy;tex\+=dFdx\(tex\)\*lf_to\.x\+dFdy\(tex\)\*lf_to\.y;\}float dist/.test(two), two);
		// another program's text, or one written another way (a later MapLibre): as it is, or the edge alone
		[ 'void main() {}', text.replace('0.105', '0.2'), text.replace('EDGE_GAMMA', 'EDGE') ].forEach((t) => assert.strictEqual(h.crispText(t, 2), t));
		assert.strictEqual(h.crispText(text.replace('v_data0.xy', 'v_data0.st'), 2), one.replace('v_data0.xy', 'v_data0.st'));
		assert.strictEqual(h.crispText(text.replace('uniform bool u_is_text;', ''), 2), one.replace('uniform bool u_is_text;', ''));
		// the graphics chip: takes the changed text; where it won't, MapLibre's own
		const run = (takes) => {
			const gl = { COMPILE_STATUS: 7, shaderSource(s, t) { s.text = t; }, compileShader(s) { s.ok = takes(s.text); s.times = (s.times || 0) + 1; }, getShaderParameter: (s, k) => k === 7 && s.ok };
			let dropped = 0, again = 0;
			const map = { painter: { programCache: { destroy: () => dropped++ } }, triggerRepaint: () => again++, getCanvas: () => ({ getContext: (t) => (t === 'webgl2' ? gl : null) }) };
			const make = (t) => { const s = {}; gl.shaderSource(s, t); gl.compileShader(s); return [ s.text, s.ok, s.times ]; };
			const out = [ 2, 1, 2 ].map((cell) => { h.crispNames(map, cell); return [ make(text), make('void main() {}') ]; });
			assert.deepStrictEqual([ dropped, again ], [ 3, 3 ]);
			return out;
		};
		const plain = [ 'void main() {}', true, 1 ];
		assert.deepStrictEqual(run(() => true), [ [ [ two, true, 1 ], plain ], [ [ one, true, 1 ], plain ], [ [ two, true, 1 ], plain ] ], 'and changed back and forth, never on top of each other');
		assert.deepStrictEqual(run((t) => !t.includes('lf_to')), [ [ [ text, true, 2 ], plain ], [ [ one, true, 1 ], plain ], [ [ text, true, 2 ], plain ] ]);
		// no way in (a later MapLibre): left alone
		h.crispNames({ getCanvas: () => ({ getContext: () => null }) }, 2);
		h.crispNames({ painter: {}, getCanvas: () => ({ getContext: () => { throw new Error('no'); } }) }, 2);
	});
	await check('Globe pressed with all of the world in view: the globe as large as the map, not a small ball in it', () => {
		const run = (more, on) => {
			let idle = null; const fits = [];
			const page = Object.assign(Object.create(v), { applyProjection() {}, applyLimits() {}, renderRegions() {}, regionSec: null, fitWorldView: (a) => fits.push(a), map: { once: (ev, f) => { idle = f; } } }, more);
			page.setGlobe(on); idle(); return fits;
		};
		assert.deepStrictEqual([ run({ fitWorld: true }, true), run({ fitWorld: false, atFloor: true }, true), run({ fitWorld: false, atFloor: false }, true) ], [ [ true ], [ true ], [] ]);
		assert.deepStrictEqual([ run({ fitWorld: true, globe: true }, false), run({ fitWorld: false, globe: true }, false) ], [ [ false ], [] ]);
	});
	await check('every theme\'s panel in one solid colour: see-through ones would take the sharp edges from its text', () => {
		Object.keys(h.THEMES).forEach((k) => assert(/^#[0-9a-f]{6}$/i.test(h.THEMES[k].ui.panel), k + ' ' + h.THEMES[k].ui.panel));
	});
	await check('places on the map for the effects: flat, on an endless map, on the globe, none without a map', () => {
		const near = (a, b, e) => assert(Math.abs(a - b) <= (e || 0.01), a + ' is not ' + b);
		const merc = (lat) => Math.log(Math.tan(Math.PI / 4 + lat * Math.PI / 360)) * 180 / Math.PI;
		const flat = (c, k) => ({ getCenter: () => c, project: (p) => ({ x: 500 + (p[0] - c.lng) * k, y: 300 - (merc(p[1]) - merc(c.lat)) * k }) });
		const v = { styleReady: true, globe: false, endless: false, map: flat({ lng: 10, lat: 20 }, 4) };
		let P = h.mapPlaces(v, 600);
		assert(!P.globe); near(P.world, 1440); near(P.left, 500 - 190 * 4);
		[ [ 0, 0 ], [ -74, 40.7 ], [ 151.2, -33.9 ], [ 100, -70 ] ].forEach((q) => { const p = P.at(q[0], q[1]), m = v.map.project(q); near(p[0], m.x); near(p[1], m.y); assert(p[2]); });
		near(P.at(0, 0, 30)[1], P.at(0, 0)[1] - 30);
		// an endless map moved on past the date line: the place nearest its middle
		Object.assign(v, { endless: true, map: flat({ lng: 170, lat: 0 }, 4) }); P = h.mapPlaces(v, 600);
		near(P.at(-170, 0)[0], 500 + 20 * 4); near(P.at(151.2, 0)[0], 500 - 18.8 * 4);
		// the globe: the middle in the middle, the other side out of sight, nothing on the ground past its edge - what stands high above it shows there
		const globe = { getCenter: () => ({ lng: 10, lat: 0 }), project: (p) => { const H = 900, R = 250, D = 1 + H / R, l = (p[0] - 10) * Math.PI / 180, f = p[1] * Math.PI / 180, z = Math.cos(f) * Math.cos(l), q = H / (D - z); return { x: 500 + q * Math.cos(f) * Math.sin(l), y: 300 - q * Math.sin(f) }; } };
		P = h.mapPlaces({ styleReady: true, globe: true, map: globe }, 600);
		assert(P.globe); near(P.R, 250, 0.1); near(P.rim, 900 / Math.sqrt(4.6 * 4.6 - 1), 0.1);
		[ [ 10, 0 ], [ 40, 30 ], [ -20, -45 ] ].forEach((q) => { const p = P.at(q[0], q[1]), m = globe.project(q); near(p[0], m.x, 0.2); near(p[1], m.y, 0.2); assert(p[2], 'in sight'); });
		assert(!P.at(-170, 0)[2] && !P.at(100, 0)[2]); for (let lon = -180; lon < 180; lon += 5) assert(Math.hypot(P.at(lon, 0)[0] - 500, P.at(lon, 0)[1] - 300) <= P.rim + 0.1);
		assert(P.at(100, 0, 40)[0] - 500 > P.rim, 'high above the edge');
		[ {}, { map: globe }, { map: {}, styleReady: true }, { styleReady: true, map: { getCenter: () => ({ lng: 0, lat: 0 }), project: () => ({ x: 0, y: 0 }) } } ].forEach((x) => assert.strictEqual(h.mapPlaces(x, 600), null));
	});
	await check('the penguins keep to the coast', () => {
		for (let lon = -14; lon <= 162; lon += 3) assert(h.iceEdge(lon) < -66 && h.iceEdge(lon) > -73, 'the coast at ' + lon);
	});
	await check('a backdrop behind the map: its sea see-through - and only the sea; the coasts without the date line\'s cut', () => {
		const text = 'void main() {vec4 color=u_color;fragColor=color*opacity;}';
		assert.strictEqual(h.clearSea(text, ''), text); assert.strictEqual(h.clearSea('fragColor=color*2.0;', '#03050f'), 'fragColor=color*2.0;', 'another program: as it is');
		assert(h.clearSea(text, '#03050f').includes('fragColor=color*opacity;if (opacity==1.0 && distance(color,vec4(0.01176,0.01961,0.05882,1.0))<0.003) fragColor=vec4(0.0);}'), h.clearSea(text, '#03050f'));
		const vb = { version: 8, sources: { openmaptiles: { type: 'vector' } }, layers: [ { id: 'background', type: 'background', paint: {} }, { id: 'water', type: 'fill', source: 'openmaptiles', 'source-layer': 'water', paint: {} }, { id: 'road', type: 'line', source: 'openmaptiles', 'source-layer': 'transportation', paint: {} } ] };
		const back = h.THEME_ORDER.filter((k) => h.THEMES[k].back);
		assert.deepStrictEqual(back, [ 'spiral', 'nebula' ]);
		back.forEach((k) => {
			const t = h.THEMES[k], st = h.themedStyle(vb, t), ids = st.layers.map((l) => l.id), by = (id) => st.layers.find((l) => l.id === id);
			assert(h.SKY_PARTS[t.back], k + ' has a picture'); assert.strictEqual(by('background').paint['background-opacity'], t.map.glass);
			assert.strictEqual(by('water').paint['fill-color'], t.map.water);
			assert.deepStrictEqual(ids.slice(0, 8), [ 'background', 'water', 'lf-coast-glow', 'lf-coast', 'lf-dateline0', 'lf-dateline1', 'lf-dateline2', 'lf-dateline3' ]);
			[ 0, 1, 2, 3 ].forEach((i) => { const l = by('lf-dateline' + i); assert(l.type === 'fill' && l.paint['fill-color'] === t.map.water && l.paint['fill-antialias'] === false); st.sources[l.source].data.geometry.coordinates.forEach((q) => q[0].forEach((c) => assert(Math.abs(c[0]) <= 180 && Math.abs(c[0]) >= 178))); });
			// nothing else in the sea's colour: it would let the backdrop through
			assert.deepStrictEqual([ 'land', 'landuse', 'road', 'building', 'border' ].filter((x) => t.map[x] === t.map.water), []);
		});
		assert(!h.themedStyle(vb, h.THEMES.cyberpunk).layers.some((l) => /^lf-dateline/.test(l.id)), 'the other coasts as before');
		// every name over a backdrop, which can be bright, has a dark rim - also those that are drawn bolder in their own colour elsewhere
		const names = { version: 8, sources: {}, layers: [ [ 'water_name', 'Noto Sans Italic' ], [ 'place_town', 'Noto Sans Regular' ], [ 'label_country_1', 'Noto Sans Bold' ], [ 'label_city_capital', 'Noto Sans Bold' ] ].map((x) =>
			({ id: x[0], type: 'symbol', layout: { 'text-field': '{name}', 'text-font': [ x[1] ] }, paint: { 'text-halo-width': 1 } })) };
		back.forEach((k) => h.themedStyle(names, h.THEMES[k]).layers.forEach((l) => { const p = l.paint; assert(p['text-halo-color'] === h.THEMES[k].map.halo && p['text-halo-width'] === 2 && p['text-color'] !== p['text-halo-color'], k + ' ' + l.id); }));
		assert.strictEqual(h.themedStyle(names, h.THEMES.antarctica).layers.find((l) => l.id === 'water_name').paint['text-halo-color'], h.THEMES.antarctica.map.waterLabel, 'the other styles as before');
		assert(!('background-opacity' in h.themedStyle(vb, h.THEMES.midnight).layers[0].paint));
		// ice: Antarctica and Greenland right on the land, under the sea; the other styles have none
		const ice = h.themedStyle(vb, h.THEMES.antarctica); assert.deepStrictEqual(ice.layers.slice(0, 3).map((l) => l.id), [ 'background', 'lf-ice', 'water' ]); assert.strictEqual(ice.layers[1].paint['fill-color'], h.THEMES.antarctica.map.ice);
		assert(!h.themedStyle(vb, h.THEMES.winter).layers.some((l) => l.id === 'lf-ice'));
		// the map's programs are made anew when the sea has to be see-through, and when it no longer has to
		const seen = [], page = Object.assign(Object.create(v), { slowGl: true, themeName: 'nebula', mapNode: { clientWidth: 900, clientHeight: 600 } });
		const gl = { COMPILE_STATUS: 7, shaderSource(s, t) { s.text = t; }, compileShader() {}, getShaderParameter: () => true };
		page.map = { getCanvas: () => ({ getContext: () => gl }), painter: { programCache: { destroy: () => seen.push('made anew') } }, triggerRepaint() {}, setPixelRatio: (r) => seen.push(r) };
		const now = () => { const s = {}; gl.shaderSource(s, text); return s.text; };
		page.sharpen(); page.sharpen(); assert.deepStrictEqual(seen, [ 'made anew' ]); assert(now().includes('fragColor=vec4(0.0)'));
		page.themeName = 'midnight'; page.sharpen(); page.sharpen(); assert.deepStrictEqual(seen, [ 'made anew', 'made anew' ]); assert.strictEqual(now(), text);
		assert.deepStrictEqual(h.skyBack('', {}), []);
	});
	await check('Storm and Retro arcade themes', () => {
		[ 'storm', 'arcade' ].forEach((k) => { assert(h.THEMES[k].dark); assert.strictEqual(h.THEMES[k].fx, k); });
		assert(h.THEMES.arcade.map.upper, 'arcade names in capitals');
	});
	await check('Cyberpunk and Treasure map themes: their decorations', () => {
		assert(h.THEMES.cyberpunk.dark && !h.THEMES.pirate.dark);
		assert.strictEqual(h.THEMES.cyberpunk.fx, 'cyberpunk');
		assert(h.THEMES.cyberpunk.map.glow && h.THEMES.cyberpunk.map.coast, 'neon: glowing names and coastlines');
		assert(!('tactical' in h.THEMES), 'Tactical is gone'); assert.strictEqual(h.THEMES.pirate.fx, 'pirate');
		assert.strictEqual(h.THEMES.winter.fx, 'winter'); assert.strictEqual(h.THEMES.terminal.fx, 'terminal');
		// glowing names (countries): a blurred halo in the glow colour; sea names in bold type keep the plain halo
		const boldly = { 'text-field': '{name}', 'text-font': [ 'Noto Sans Bold' ] };
		const base = { version: 8, sources: {}, layers: [ { id: 'place_country', type: 'symbol', layout: boldly, paint: {} }, { id: 'water_name', type: 'symbol', layout: boldly, paint: {} } ] };
		const w = h.themedStyle(base, h.THEMES.winter);
		assert.strictEqual(w.layers[0].paint['text-halo-color'], h.THEMES.winter.map.glow);
		assert(w.layers[0].paint['text-halo-blur'] > 0);
		assert.strictEqual(w.layers[1].paint['text-halo-color'], h.THEMES.winter.map.halo);
		assert(!('text-halo-blur' in h.themedStyle(base, h.THEMES.midnight).layers[0].paint), 'other themes: no glow');
		// Terminal: names in capitals and glowing coastlines right above the water
		const vb = { version: 8, sources: { openmaptiles: { type: 'vector' } }, layers: [
			{ id: 'background', type: 'background' }, { id: 'water', type: 'fill', 'source-layer': 'water', paint: {} },
			{ id: 'road', type: 'line', paint: {} }, { id: 'place_city', type: 'symbol', layout: { 'text-field': '{name}' }, paint: {} } ] };
		const tm = h.themedStyle(vb, h.THEMES.terminal);
		assert.deepStrictEqual(tm.layers.map((l) => l.id), [ 'background', 'water', 'lf-coast-glow', 'lf-coast', 'lf-coast-dateline', 'road', 'place_city' ]);
		assert.strictEqual(tm.layers[6].layout['text-transform'], 'uppercase');
		// the sea's cut along the date line (an edge of the water too) painted over in the sea's colour, both sides of the world
		assert.strictEqual(tm.layers[4].paint['line-color'], h.THEMES.terminal.map.water);
		const dl = tm.sources['lf-dateline'].data.geometry.coordinates;
		assert.deepStrictEqual(dl.map((l) => l[0][0]), [ 180, 180, -180, -180 ]);
		assert(dl.every((l) => l[0][0] === l[1][0]), 'straight along the line');
		assert(!dl.some((l) => Math.min(l[0][1], l[1][1]) < -16.9 && Math.max(l[0][1], l[1][1]) > -16.4), 'Fiji left alone');
		assert.strictEqual(tm.layers[3].paint['line-color'], h.THEMES.terminal.map.coast);
		assert.strictEqual(h.themedStyle(vb, h.THEMES.midnight).layers.length, 4, 'others: no coastlines');
		assert(!('text-transform' in h.themedStyle(vb, h.THEMES.winter).layers[3].layout), 'others: names as they are');
	});
	await check('dots fade as a server goes quiet', () => {
		const ctx = { zone: 'z', range: 'active', circles: { z: [] }, polygons: { z: [] }, countries: [], rules: { allow: [], block: [] },
			servers: h.parseServers('1.1.1.1 in 10 10 DE 1\n2.2.2.2 in 20 20 FR 1\n'),
			live: { time: 1, zones: { z: { active: { '1.1.1.1': 0, '2.2.2.2': 15 }, active_window: 15 } } },
			classify: v.classify, classifyFast: v.classifyFast, beginClassify: v.beginClassify, endClassify: v.endClassify, effective: v.effective, ruleFor: v.ruleFor, visibleServers: v.visibleServers, inRange: v.inRange,
			routerNow: v.routerNow, activeSet: v.activeSet, activeWindow: v.activeWindow, rateSet: v.rateSet, isActive: v.isActive, isBlocked: () => false };
		const f = Object.fromEntries(v.serverFeatures.call(ctx).map((x) => [ x.properties.ips, x.properties.fade ]));
		assert(f['1.1.1.1'] > 0.9 && f['2.2.2.2'] <= 0.31, JSON.stringify(f));
	});
	await check('open countdown runs locally between router updates', () => {
		const ctx = { openUntil: Date.now() + 7400 };
		assert.strictEqual(v.openLeft.call(ctx), 8);
		ctx.openUntil = Date.now() - 10;
		assert.strictEqual(v.openLeft.call(ctx), 0);
		assert.strictEqual(v.openLeft.call({ openUntil: 0 }), 0);
	});
	await check('shapes in each theme\'s own colour, clear against the map and unlike the server dots', () => {
		const rgb = (c) => [ 1, 3, 5 ].map((i) => parseInt(c.substr(i, 2), 16));
		const lum = (c) => { const [ r, g, b ] = rgb(c).map((v) => { v /= 255; return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); }); return 0.2126 * r + 0.7152 * g + 0.0722 * b; };
		const contrast = (a, b) => { const x = lum(a), y = lum(b); return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05); };
		const dist = (a, b) => { const p = rgb(a), q = rgb(b); return Math.hypot(p[0] - q[0], p[1] - q[1], p[2] - q[2]); };
		const colours = new Set();
		h.THEME_ORDER.forEach((k) => {
			const t = h.THEMES[k], o = t.overlay;
			assert(/^#[0-9a-f]{6}$/.test(o.circle) && /^#[0-9a-f]{6}$/.test(o.circleSel), k);
			colours.add(o.circle);
			[ 'allowed', 'blocked', 'unknown' ].forEach((d) => assert(dist(o.circle, o[d]) > 90, k + ': shapes too close to the ' + d + ' dots'));
			if (t.map) [ 'land', 'water' ].forEach((m) => assert(contrast(o.circle, t.map[m]) >= 3, k + ': shapes hard to see on ' + m + ' (' + contrast(o.circle, t.map[m]).toFixed(2) + ')'));
			// the dots in the style's own colours: allowed and blocked far apart, both clear on the land
			assert(dist(o.allowed, o.blocked) > 150, k + ': allowed and blocked dots too alike');
			[ 'allowed', 'blocked' ].forEach((d) => assert(contrast(o[d], h.inkOn(o[d])) >= 4.5, k + ': the number hard to read on the ' + d + ' dots'));
			if (t.map) [ 'allowed', 'blocked' ].forEach((d) => assert(contrast(o[d], t.map.land) >= 2.5, k + ': ' + d + ' dots hard to see on land (' + contrast(o[d], t.map.land).toFixed(2) + ')'));
		});
		assert(colours.size >= 7, 'the themes have their own shape colours');
	});
	await check('the globe stands out from the space around it in every theme (its sea is the flat map\'s surroundings)', () => {
		const rgb = (c) => [ 1, 3, 5 ].map((i) => parseInt(c.substr(i, 2), 16));
		const lum = (c) => { const [ r, g, b ] = rgb(c).map((v) => { v /= 255; return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); }); return 0.2126 * r + 0.7152 * g + 0.0722 * b; };
		const contrast = (a, b) => { const x = lum(a), y = lum(b); return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05); };
		assert.strictEqual(h.mixHex('#000000', '#ffffff', 0.5), '#808080');
		assert.strictEqual(h.mixHex('#102030', '#102030', 0.7), '#102030');
		h.THEME_ORDER.forEach((k) => {
			const t = h.THEMES[k], sp = h.spaceColor(t), sea = (t.map && t.map.water) || t.sea || '#0b1622';
			assert(/^#[0-9a-f]{6}$/.test(sp), k + ': ' + sp);
			assert(contrast(sp, sea) >= 1.3, k + ': the globe\'s sea melts into the space (' + contrast(sp, sea).toFixed(2) + ')');
			if (t.map) assert(contrast(sp, t.map.land) >= 1.25, k + ': its land melts into the space (' + contrast(sp, t.map.land).toFixed(2) + ')');
		});
		assert.strictEqual(h.THEMES.light.sea, '#c2c8ca', 'Light: the basemap\'s own sea past the world\'s edge, not a dark strip');
		assert.strictEqual(h.THEMES.satellite.sea, '#15233e', 'Satellite: the imagery\'s own sea past the world\'s edge (its Arctic fill), not a dark fallback');
	});
	await check('address lists: comments, separators, junk, duplicates', () => {
		const r = h.parseAddressList('# LobbyFence whitelist\n80.20.0.1, 80.20.0.2;  2a00:1450::/32 # relay\nnot-an-ip 80.20.0.1\r\n10.0.0.0/8\n');
		assert.deepStrictEqual(r.list, [ '80.20.0.1', '80.20.0.2', '2a00:1450::/32', '10.0.0.0/8' ]);
		assert.strictEqual(r.ignored, 1);
		assert.deepStrictEqual(h.parseAddressList('').list, []);
	});
	await check('exported list round-trips through the parser', () => {
		const ctx = { zone: 'z', rules: { allow: [ '1.2.3.4', 'fd00::/8' ], block: [] } };
		const m = loadView('map.js', Object.assign({}, stubs, { uci: { get: () => ({ label: 'My game' }) } }));
		const text = m.listText.call(ctx, 'allow');
		assert(/^# LobbyFence whitelist/.test(text) && /My game/.test(text));
		assert.deepStrictEqual(h.parseAddressList(text).list, [ '1.2.3.4', 'fd00::/8' ]);
	});
	await check('a server allowed while a refresh is on its way stays allowed: the status read before has the old lists', async () => {
		let lists = { allow: [], block: [ '45.10.0.1' ] }, asked, answer;
		const live = () => new Promise((ok) => { answer = () => ok({ code: 0, stdout: '{"time":1,"zones":{}}' }); asked(); });
		const m = loadView('map.js', Object.assign({}, stubs, { fs: {
			read: (f) => Promise.resolve(/status/.test(f) ? JSON.stringify({ zones: [ Object.assign({ id: 'z1', rev: 1 }, lists) ] }) : ''),
			exec: (cmd, args) => {
				if (args[0] === 'live') return live();
				lists = { allow: [ '45.10.0.1' ], block: [] };
				return Promise.resolve({ code: 0, stdout: JSON.stringify(Object.assign({ ok: true }, lists)) });
			}
		} }));
		const v = Object.assign(Object.create(m), { zone: 'z1', servers: [], rules: { allow: [], block: [ '45.10.0.1' ] }, checkUpdated: () => false, editingPanel: () => true });
		[ 'drawServers', 'renderServers', 'renderRegions', 'renderStatus', 'refreshPopup' ].forEach((f) => { v[f] = () => {}; });
		const pass = async (meanwhile) => { const go = new Promise((ok) => { asked = ok; }), done = v.refresh(); await go; await meanwhile(); answer(); await done; };
		await pass(() => v.setRule('allow', [ '45.10.0.1' ]));
		assert.deepStrictEqual(v.rules, { allow: [ '45.10.0.1' ], block: [] }, 'answered during the refresh');
		await new Promise((ok) => setTimeout(ok, 5));
		lists = { allow: [ '45.10.0.1', '9.9.9.9' ], block: [] };      // (another browser's change)
		await pass(() => {});
		assert.deepStrictEqual(v.rules, lists, 'the next refresh has the router\'s lists again');
	});
	await check('settings changed in another window: this page loads itself again, once nothing is in hand here', async () => {
		const mine = [ { '.name': 'globals', '.type': 'globals', '.index': 0, enabled: '1' }, { '.name': 'z1', '.type': 'zone', '.index': 1, mode: 'monitor', circle: [ '40,8,500' ] } ];
		let theirs, asked = 0, loads = 0, win = false;
		document.body = { classList: { contains: () => win } };
		const m = loadView('map.js', Object.assign({}, stubs, { uci: { get: () => null, sections: () => mine, callLoad: () => { asked++; return theirs === 'gone' ? Promise.reject(new Error('no answer')) : Promise.resolve(theirs); } } }));
		const v = Object.assign(Object.create(m), { dirty: {}, app: null, full: false, status: {}, editingPanel: () => false, reloadPage: () => { loads++; } });
		const see = async (no) => { v.status = no == null ? {} : { conf: no }; v.checkSettings(); await new Promise((ok) => setTimeout(ok, 2)); };
		const copy = () => ({ z1: { mode: 'monitor', circle: [ '40,8,500' ], '.name': 'z1', '.type': 'zone', '.index': 7, '.anonymous': false }, globals: { enabled: '1', '.name': 'globals', '.type': 'globals' } });
		await see(null); assert.strictEqual(asked, 0, 'an older LobbyFence on the router: no number, no question');
		await see(4); await see(4); assert.strictEqual(asked, 0, 'the first number is where it starts');
		theirs = copy(); await see(5); assert.deepStrictEqual([ asked, loads ], [ 1, 0 ], 'this page\'s own Save & Apply: the same settings');
		await see(5); assert.strictEqual(asked, 1, 'and not asked again');
		theirs = copy(); theirs.z1.mode = 'enforce'; theirs.z1.strict = '1';
		for (const [ what, on, off ] of [ [ 'a moved shape', () => { v.dirty.z1 = true; }, () => { v.dirty = {}; } ], [ 'a save under way', () => { v.saving = true; }, () => { v.saving = false; } ],
			[ 'a polygon being drawn', () => { v.drawMode = 'polygon'; }, () => { v.drawMode = null; } ], [ 'the full screen', () => { v.full = true; }, () => { v.full = false; } ],
			[ 'a box being typed in', () => { v.editingPanel = () => true; }, () => { v.editingPanel = () => false; } ],
			[ 'an open window (New zone...)', () => { win = true; }, () => { win = false; } ] ]) {
			on(); await see(6); assert.deepStrictEqual([ asked, loads ], [ 1, 0 ], what + ' is not thrown away'); off();
		}
		theirs = 'gone'; await see(6); assert.deepStrictEqual([ asked, loads ], [ 2, 0 ], 'no answer: later');
		theirs = {}; await see(6); assert.deepStrictEqual([ asked, loads ], [ 3, 0 ], 'an empty answer is none');
		theirs = copy(); theirs.z1.mode = 'enforce'; await see(6); assert.deepStrictEqual([ asked, loads ], [ 4, 1 ], 'Monitor here, Enforce on the router');
		theirs = copy(); theirs.z1.circle = [ '40,8,500', '1,2,3' ]; v.confSeen = 6; await see(7); assert.strictEqual(loads, 2, 'another shape');
		theirs = copy(); delete theirs.z1; v.confSeen = 7; await see(8); assert.strictEqual(loads, 3, 'a zone deleted there');
		delete document.body;
	});
	/* ---- Ports… -> Share these ports… (real numbers: five Overwatch matches on a PlayStation) */
	const T0 = 1798012803, SEEN = [ [ 26523, 11804, 657, 949, 13, 28039 ], [ 26512, 9664, 279, 591, 13, 19328 ], [ 26507, 15287, 21, 1759, 20, 15359 ], [ 26574, 11059, 1173, 1530, 17, 11059 ],
		[ 26592, 2106, 466, 657, 8, 2941 ], [ 26503, 47, 1124, 1551, 15, 138 ], [ 40192, 388, 1405, 1759, 17, 776 ] ]
		.map((r) => ({ proto: 'udp', port: r[0], servers: 1, peak: r[1], first: T0 + r[2], last: T0 + r[3], passes: r[4], total: r[5] }));
	await check('port ranges as text: sorted, touching and overlapping ones joined', () => {
		assert.strictEqual(h.rangesText([ [ 300, 399 ], [ 100, 199 ], [ 200, 210 ], [ 205, 250 ], [ 5000, 5000 ] ]), '100-250, 300-399, 5000');
		assert.strictEqual(h.rangesText([]), '');
	});
	await check('how long the router watched the game: busy ports of the zone only, two at once not counted double', () => {
		assert.strictEqual(h.playedMinutes(SEEN, [ [ 26500, 26599 ] ], 20), 23, '71 passes of 20 s');
		assert.strictEqual(h.playedMinutes(SEEN, [ [ 27000, 27099 ] ], 20), 0, 'nothing seen there');
		assert.strictEqual(h.playedMinutes([ 26500, 26600 ].map((p) => ({ port: p, peak: 900, first: T0, last: T0 + 580, passes: 30 })), [ [ 26500, 26699 ] ], 20), 10, 'game and voice at the same time: 10 minutes, not 20');
	});
	const srv = (ip, lat, lon, ts) => ({ ip, lat, lon, ts: ts == null ? T0 : ts });
	await check('the map\'s last day of play: servers share a few places, players are each in a town of their own, relays are counted', () => {
		const amazon = [], homes = [];
		for (let i = 0; i < 30; i++) amazon.push(srv('3.120.' + i + '.9', 50.11 + i % 3 / 1000, 8.68, T0 - i * 60));
		for (let i = 0; i < 12; i++) homes.push(srv('93.184.' + i + '.7', 44 + i, 5 + i));
		assert.deepStrictEqual(h.seenOnMap(amazon), { n: 30, places: 1, known: 30, relays: 0, other: 0, otherPlaces: 0 }, 'a data centre');
		assert.deepStrictEqual(h.seenOnMap(homes), { n: 12, places: 12, known: 0, relays: 0, other: 12, otherPlaces: 12 }, 'players');
		assert.deepStrictEqual(h.seenOnMap(amazon.concat(homes, srv('155.133.248.4', 50.11, 8.68), srv('2001:db8::7', 47.5, 19.04))),
			{ n: 44, places: 14, known: 31, relays: 1, other: 13, otherPlaces: 13 }, 'all at once');
		assert.deepStrictEqual(h.seenOnMap([ srv('93.184.1.7', 44, 5, T0 - 86401), srv('3.120.1.9', 50.11, 8.68), srv('3.120.2.9', null, null) ]),
			{ n: 1, places: 1, known: 1, relays: 0, other: 0, otherPlaces: 0 }, 'older than the last day of play, or not located: left out');
		assert.deepStrictEqual(h.seenOnMap([]), { n: 0, places: 0, known: 0, relays: 0, other: 0, otherPlaces: 0 });
	});
	await check('relays: Steam\'s networks and the ports that connect players; peer-to-peer games', () => {
		assert([ '155.133.252.37', '162.254.195.70', '103.28.54.183', '45.121.184.27' ].every((ip) => h.inNetworks(ip, h.RELAY_NETWORKS) && h.inServerNetwork(ip)), 'Steam');
		assert(![ '3.120.1.9', '128.116.30.33', '93.184.1.7', '162.254.200.1', 'x' ].some((ip) => h.inNetworks(ip, h.RELAY_NETWORKS)), 'not Steam');
		assert([ 3478, 3479, 4379, 4380, 19302 ].every((p) => h.inRanges(p, h.RELAY_PORTS)) && ![ 3477, 3482, 4378, 5000, 5349, 7777, 27015, 26523 ].some((p) => h.inRanges(p, h.RELAY_PORTS)));
		assert.deepStrictEqual(h.PRESETS.filter(h.peerGame).map((p) => p.id).sort(), [ 'dbsz', 'dbx2', 'ggst', 'gta', 'mk1', 'sf6', 'smash', 'tekken8' ]);
		assert(!h.peerGame(null));
		/* no game LobbyFence comes with narrow ports for uses such a port, but in a wide official list or peer-to-peer */
		const odd = h.PRESETS.filter((p) => !h.peerGame(p) && p.group !== 'any').filter((p) => {
			const r = h.portRanges(p.remote || []);
			return h.rangesSize(r) <= 1000 && h.RELAY_PORTS.some((x) => h.inRanges(x[0], r));
		});
		assert.deepStrictEqual(odd.map((p) => p.id), []);
	});
	const MAP = { n: 52, places: 6, known: 50, relays: 3, other: 2, otherPlaces: 1 };
	await check('what is shared: the game, the kind of device, the ports and their use - no names, addresses or times', () => {
		const t = h.portsShareText({ game: 'Star\n Racers\t3', types: [ 'ps', 'pc' ], proto: 'udp', ranges: [ [ 26500, 26599 ] ], rows: SEEN, minutes: 23, map: MAP, tested: true, version: 'LobbyFence 1.5.1' });
		assert.strictEqual(t, [ 'lobbyfence-ports 1', 'game: Star Racers 3', 'device: PlayStation + PC', 'ports: UDP 26500-26599 (100 in all, 6 seen in use)',
			'tested: in at least 10 full matches, only game servers showed up (ticked by the sender)', 'watched: about 23 min of play on them',
			'map, last day of play: 52 addresses in 6 places - 50 in known data centres (3 Steam relays), 2 elsewhere in 1 places',
			'seen (+ in these ports, - outside): port, packets, most in one pass, passes, servers at once',
			'+ udp/26523 28039 11804 13 1', '+ udp/26512 19328 9664 13 1', '+ udp/26507 15359 15287 20 1', '+ udp/26574 11059 11059 17 1', '+ udp/26592 2941 2106 8 1', '+ udp/26503 138 47 15 1',
			'- udp/40192 776 388 17 1', 'LobbyFence 1.5.1' ].join('\n'));
		assert(!/1798\d{6}/.test(t), 'no times');
		const both = h.portsShareText({ game: 'x', types: [ 'ps' ], proto: 'udp', ranges: [ [ 7700, 7799 ] ], tcp: [ [ 7790, 7799 ] ], minutes: 9, map: MAP, version: 'v',
			rows: [ [ 'udp', 7788 ], [ 'tcp', 7791 ], [ 'tcp', 7701 ] ].map((r) => ({ proto: r[0], port: r[1], servers: 1, peak: 900, first: T0, last: T0, passes: 2, total: 900 })) });
		assert(/^ports: UDP 7700-7799 \+ TCP 7790-7799 \(110 in all, 2 seen in use\)$/m.test(both) && /^\+ tcp\/7791 /m.test(both) && /^- tcp\/7701 /m.test(both), both);
		assert(/^tested: not yet$/m.test(h.portsShareText({ game: 'x', types: [ 'ps' ], ranges: [], rows: [], minutes: 0, map: MAP, version: 'v' })), 'not ticked: said so');
		const many = [];
		for (let i = 0; i < 200; i++) many.push({ proto: 'udp', port: 26000 + i * 10, servers: 1, peak: 5000, first: T0, last: T0, passes: 9, total: 123456 });
		const long = h.portsShareText({ game: 'G'.repeat(500), types: [ 'ps' ], proto: 'both', ranges: [ [ 26000, 26999 ] ], rows: many, minutes: 9999, map: MAP, tested: true, version: 'LobbyFence 1.5.1 Test 26' });
		assert(encodeURIComponent(long).length < 4200 && /^ports: UDP \+ TCP 26000-26999 \(1000 in all, 100 seen in use\)$/m.test(long) && !/G{61}/.test(long), 'short enough for a link: ' + encodeURIComponent(long).length);
	});
	await check('device labels show name, all IPv4, first IPv6 and the MAC', () => {
		assert.strictEqual(h.deviceLabel({ mac: 'aa:bb:cc:dd:ee:01', name: 'Phone', ipv4: [ '192.168.1.23' ], ipv6: [ '2601::23', '2601::24' ] }),
			'Phone - 192.168.1.23, 2601::23 +1 - AA:BB:CC:DD:EE:01');
		assert.strictEqual(h.deviceLabel({ mac: 'aa:bb:cc:dd:ee:02', name: '', ipv4: [], ipv6: [] }), 'Unnamed device - AA:BB:CC:DD:EE:02');
	});
	await check('country counts and filtered rows share one active lookup', () => {
		let calls = 0;
		const counts = {}, ctx = {
			range: 'active', ccFilter: 'DE', inRange: v.inRange, isActive: v.isActive, isBlocked: () => false,
			activeSet() { calls++; return { a: 0, b: 1, c: 8 }; }, rateSet() { return { a: 3, b: 2, c: 0 }; },
			servers: [ { ip: 'a', cc: 'DE' }, { ip: 'b', cc: 'FR' }, { ip: 'c', cc: 'DE' } ]
		};
		const rows = v.visibleServers.call(ctx, undefined, undefined, counts);
		assert.strictEqual(calls, 1);
		assert.deepStrictEqual(counts, { DE: 1, FR: 1 });
		assert.deepStrictEqual(rows, [ ctx.servers[0] ]);
	});
	await check('unchanged dots skip map work, but fading, removal and a new style redraw', () => {
		let uploads = 0, pulses = 0, source = { setData() { uploads++; } };
		let feats = [ { properties: { ips: '1.1.1.1', fade: 0.8 } } ];
		const ctx = { map: { getSource: () => source }, styleReady: true,
			serverFeatures: () => JSON.parse(JSON.stringify(feats)), pulseNew() { pulses++; } };
		const draw = () => v.drawServers.call(ctx);
		draw(); draw();
		assert.strictEqual(uploads, 1);
		feats[0].properties.fade = 0.6;
		draw();
		source = { setData() { uploads++; } };
		draw();
		feats = [];
		draw(); draw();
		assert.strictEqual(uploads, 4);
		assert.strictEqual(pulses, 6);
	});
	await check('time filter: active / hour / day / all', () => {
		const now = 1000000, srv = [ 60, 1800, 7200, 90000, 0 ].map((ago, i) => ({ ip: '1.1.1.' + i, ts: ago ? now - ago : 0 }));
		const ctx = { zone: 'z', servers: srv, live: { time: now, zones: { z: { active: [ '1.1.1.1' ] } } }, inRange: v.inRange, routerNow: v.routerNow, activeSet: v.activeSet, rateSet: v.rateSet, isActive: v.isActive, isBlocked: () => false };
		const count = (r) => { ctx.range = r; return v.visibleServers.call(ctx).map((x) => x.ip); };
		assert.deepStrictEqual(count('active'), [ '1.1.1.1' ], 'active = live traffic, even if seen recently otherwise');
		assert.deepStrictEqual([ count('hour').length, count('day').length, count('all').length ], [ 2, 3, 5 ]);
		ctx.live = { time: now, zones: { z: { active: [] } } };
		assert.deepStrictEqual(count('active'), [], 'nothing in use -> nothing shown');
		ctx.live = { time: now, zones: { z: { active: { '1.1.1.3': 4 }, active_window: 15 } } };
		assert.deepStrictEqual(count('active'), [ '1.1.1.3' ], 'object form with ages');
		assert.deepStrictEqual(v.activeSet.call(ctx), { '1.1.1.3': 4 });
		/* keep-alive pings to an allowed server: seen 2 s ago but only 0.2 packets/s -> not active */
		ctx.live = { time: now, zones: { z: { active: { '1.1.1.0': 2, '1.1.1.1': 0, '1.1.1.2': 2, '1.1.1.3': 9 },
			rate: { '1.1.1.0': 0.2, '1.1.1.1': 30, '1.1.1.2': -1, '1.1.1.3': -1 }, active_window: 15 } } };
		assert.deepStrictEqual(count('active'), [ '1.1.1.1', '1.1.1.2' ], 'rate >= 1 pkt/s, or a packet in the last 3 s before a rate exists');
		ctx.live = { time: now };   /* old router without the live list: recently seen */
		assert.deepStrictEqual(count('active'), [ '1.1.1.0' ]);
	});
	await check('a relay the zone always blocks: blocked, unless you allow it', () => {
		const s = h.parseServers('166.117.234.156 relay - - -- 1\n')[0], ctx = { zone: 'z', circles: { z: [ { lat: 0, lon: 0, r: 20000 } ] }, polygons: {}, countries: [], rules: { allow: [], block: [] },
			classify: v.classify, ruleFor: v.ruleFor };
		assert.strictEqual(v.effective.call(ctx, s), 'out');
		ctx.rules.allow = [ '166.117.0.0/16' ];
		assert.strictEqual(v.effective.call(ctx, s), 'in');
	});
	await check('Active now: a blocked server the game keeps trying stays in the list between its tries', () => {
		const srv = h.parseServers('1.1.1.1 out 10 10 DE 1\n2.2.2.2 in 50 8 DE 1\n3.3.3.3 unloc - - -- 1\n4.4.4.4 out 10 10 DE 1\n');
		const ctx = (mode) => ({ zone: 'z', range: 'active', circles: { z: [ { lat: 50, lon: 8, r: 100 } ] }, polygons: { z: [] }, countries: [], rules: { allow: [], block: [] }, servers: srv,
			live: { time: 1, zones: { z: { active: { '1.1.1.1': 9, '2.2.2.2': 9, '3.3.3.3': 12 }, rate: { '1.1.1.1': 0.1, '2.2.2.2': 0.1, '3.3.3.3': -1 }, active_window: 15 } } },
			zoneMode: () => mode, classify: v.classify, effective: v.effective, ruleFor: v.ruleFor, inRange: v.inRange, routerNow: v.routerNow,
			activeSet: v.activeSet, rateSet: v.rateSet, isActive: v.isActive, isBlocked: v.isBlocked });
		const seen = (mode) => v.visibleServers.call(ctx(mode)).map((x) => x.ip).join();
		assert.strictEqual(seen('strict'), '1.1.1.1,3.3.3.3', 'strict: outside, and without a place - not the allowed one it only pings, nor one it left');
		assert.strictEqual(seen('enforce'), '1.1.1.1');
		assert.strictEqual(seen('monitor'), '', 'nothing is blocked there');
	});
	await check('Delete removes the selected shape', () => {
		let changed = 0;
		const ctx = { zone: 'z', circles: { z: [ { lat: 1, lon: 1, r: 5 } ] }, polygons: { z: [ [ [ 0, 0 ], [ 1, 0 ], [ 1, 1 ] ] ] },
			selected: { kind: 'polygon', idx: 0 }, regionsChanged() { changed++; }, drawServers() {} };
		assert.strictEqual(v.deleteSelected.call(ctx), true);
		assert.deepStrictEqual(ctx.polygons.z, []);
		assert.strictEqual(ctx.circles.z.length, 1);
		assert.strictEqual(ctx.selected, null);
		assert.strictEqual(v.deleteSelected.call(ctx), false, 'nothing selected');
		assert.strictEqual(changed, 1);
	});
	await check('polygons: parse, normalise across the antimeridian, format', () => {
		const p = h.parsePolygons([ '60,175;70,175;70,-175;60,-175', '1,2', 'x,1;2,3;4,5', '10,20;10,30;20,25' ]);
		assert.strictEqual(p.length, 2);
		assert.deepStrictEqual(p[0].map((q) => q[0]), [ 175, 175, 185, 185 ], 'continuous longitudes');
		assert.strictEqual(h.formatPolygon(p[0]), '60.0000,175.0000;70.0000,175.0000;70.0000,185.0000;60.0000,185.0000');
		assert.deepStrictEqual(h.parsePolygons([ h.formatPolygon(p[1]) ])[0], p[1], 'round trip');
		assert(h.inPolygon(p[0], 65, 179.9) && h.inPolygon(p[0], 65, -179.9) && !h.inPolygon(p[0], 65, 170));
	});
	await check('map and router agree on every polygon decision', () => {
		const { execFileSync } = require('child_process');
		const AWK = path.join(__dirname, '../files/usr/share/lobbyfence/lobbyfence.awk');
		const polys = [
			'47,5;55,5;55,15;47,15',                                   // box over Germany
			'60,175;70,175;70,-175;60,-175',                           // across the antimeridian
			'30,-120;45,-120;45,-100;38,-110;30,-100',                 // concave (notch)
			'70,-30;84,-30;84,40;70,40'                                // far north (Mercator stretch)
		];
		let rnd = 12345;
		const r = () => (rnd = (rnd * 1103515245 + 12345) % 2147483648) / 2147483648;
		const pts = [];
		for (let i = 0; i < 1500; i++) pts.push([ +(r() * 170 - 85).toFixed(3), +(r() * 360 - 180).toFixed(3) ]);
		const tmp = require('os').tmpdir();
		const cache = path.join(tmp, 'lf_poly_cache'), ips = path.join(tmp, 'lf_poly_ips');
		fs.writeFileSync(cache, pts.map((p, i) => `10.${i >> 8 & 255}.${i & 255}.1 ${p[0]} ${p[1]} XX 1`).join('\n') + '\n');
		fs.writeFileSync(ips, pts.map((p, i) => `10.${i >> 8 & 255}.${i & 255}.1 1`).join('\n') + '\n');
		const parsed = h.parsePolygons(polys);
		for (const awk of [ process.env.LF_TEST_AWK || 'awk' ]) {
			const out = execFileSync(awk, [ '-v', 'op=classify', '-v', 'polygons=' + polys.join(' '), '-f', AWK, cache, ips ]).toString().trim().split('\n');
			let bad = 0;
			out.forEach((line, i) => {
				const js = parsed.some((poly) => h.inPolygon(poly, pts[i][0], pts[i][1])) ? 'in' : 'out';
				if (line.split(' ')[1] !== js) bad++;
			});
			assert.strictEqual(bad, 0, bad + ' of ' + pts.length + ' points disagree (' + awk + ')');
			assert(out.filter((l) => l.split(' ')[1] === 'in').length > 20, 'enough points inside to be meaningful');
		}
	});
	await check('map and router agree on every circle decision', () => {
		const { execFileSync } = require('child_process');
		const AWK = path.join(__dirname, '../files/usr/share/lobbyfence/lobbyfence.awk');
		const circles = [ '50.1109,8.6821,800', '-17.7,178.1,1500', '75,30,3000', '23.7521,-41.6226,10646', '40,0,18000', '89.9,10,500' ];
		let rnd = 777;
		const r = () => (rnd = (rnd * 1103515245 + 12345) % 2147483648) / 2147483648;
		const pts = [];
		for (let i = 0; i < 2000; i++) pts.push([ +(r() * 180 - 90).toFixed(3), +(r() * 360 - 180).toFixed(3) ]);
		const tmp = require('os').tmpdir();
		const cache = path.join(tmp, 'lf_circ_cache'), ips = path.join(tmp, 'lf_circ_ips');
		fs.writeFileSync(cache, pts.map((p, i) => `10.${i >> 8 & 255}.${i & 255}.1 ${p[0]} ${p[1]} XX 1`).join('\n') + '\n');
		fs.writeFileSync(ips, pts.map((p, i) => `10.${i >> 8 & 255}.${i & 255}.1 1`).join('\n') + '\n');
		for (const one of circles) {
			const c = h.parseCircles([ one ])[0];
			const out = execFileSync(process.env.LF_TEST_AWK || 'awk', [ '-v', 'op=classify', '-v', 'circles=' + one, '-f', AWK, cache, ips ]).toString().trim().split('\n');
			let bad = 0, inside = 0;
			out.forEach((line, i) => {
				if (Math.abs(h.circleReach(c, pts[i][0], pts[i][1]) - 1) < 1e-6) return;   // (rounding, right on the edge)
				const js = h.inCircle(c, pts[i][0], pts[i][1]) ? 'in' : 'out';
				if (js === 'in') inside++;
				if (line.split(' ')[1] !== js) bad++;
			});
			assert.strictEqual(bad, 0, one + ': ' + bad + ' of ' + pts.length + ' points disagree');
			assert(inside > 3, one + ': enough points inside to be meaningful');
		}
	});
	await check('Align makes every edge straight: squares, rectangles, L-shapes', () => {
		const straight = (p) => p.every((q, i) => h.alignedKind(q, p[(i + 1) % p.length]));
		const rough = [ [ 10, 40.3 ], [ 20.2, 39.8 ], [ 19.7, 50.4 ], [ 10.4, 49.7 ] ];
		const sq = h.straightenPolygon(rough);
		assert(sq.length === 4 && straight(sq), 'rectangle');
		const ratio = h.mercArea(sq) / h.mercArea(rough);
		assert(ratio > 0.95 && ratio < 1.05, 'area kept: ' + ratio);
		assert(Math.abs(sq[0][0] - 10.2) < 1e-9 && Math.abs(sq[1][0] - 19.95) < 1e-9, 'meridians at the average longitude');
		// badly drawn: edges 25-35 degrees off still end up a rectangle
		const wonky = [ [ 0, 0 ], [ 10, 4 ], [ 8, 14 ], [ -3, 9 ] ];
		const w2 = h.straightenPolygon(wonky);
		assert(w2.length === 4 && straight(w2), JSON.stringify(w2));
		// an L keeps its six square corners
		const L = [ [ 0, 0 ], [ 10, 0.4 ], [ 10.3, 5 ], [ 5, 5.2 ], [ 4.8, 10 ], [ 0.2, 9.8 ] ];
		const L2 = h.straightenPolygon(L);
		assert(L2.length === 6 && straight(L2), JSON.stringify(L2));
		// a triangle or a diamond can't be made straight by snapping: the rectangle around it
		const tri = h.straightenPolygon([ [ 0, 0 ], [ 10, 0.3 ], [ 0, 10 ] ]);
		assert(tri.length === 4 && straight(tri) && tri[0][0] === 0 && tri[2][1] === 10, JSON.stringify(tri));
		const dia = h.straightenPolygon([ [ 0, 0 ], [ 10, 0.5 ], [ 20, 0 ], [ 10, -0.5 ] ]);
		assert(dia.length === 4 && straight(dia), JSON.stringify(dia));
		// an already straight shape is left as it is
		const rect = [ [ 0, 0 ], [ 5, 0 ], [ 5, 5 ], [ 0, 5 ] ];
		assert.deepStrictEqual(h.straightenPolygon(rect), rect);
		assert.strictEqual(h.edgeKind([ 0, 70 ], [ 10, 70.5 ], 12), 'h');
		assert.strictEqual(h.edgeKind([ 0, 0 ], [ 0.5, 10 ], 12), 'v');
		assert.strictEqual(h.edgeKind([ 0, 0 ], [ 10, 10 ], 12), '');
	});
	await check('address rules: IPv4 / IPv6, exact and subnets', () => {
		assert(h.cidrMatch('80.20.0.1', '80.20.0.1') && !h.cidrMatch('80.20.0.1', '80.20.0.2'));
		assert(h.cidrMatch('80.20.0.0/24', '80.20.0.77') && !h.cidrMatch('80.20.0.0/24', '80.20.1.1'));
		assert(h.cidrMatch('0.0.0.0/0', '1.2.3.4'));
		assert(h.cidrMatch('2a00:1450::/32', '2a00:1450:4001::5') && !h.cidrMatch('2a00:1450::/32', '2a00:1451::5'));
		assert(h.cidrMatch('2a00:1450:4001::5', '2a00:1450:4001:0:0:0:0:5'));
		assert(h.cidrMatch('::ffff:10.0.0.0/120', '::ffff:10.0.0.9'));
		assert(!h.cidrMatch('10.0.0.0/8', 'fd00::1') && !h.cidrMatch('fd00::/8', '10.0.0.1'));
		assert.deepStrictEqual(h.v6groups('::1'), [ 0, 0, 0, 0, 0, 0, 0, 1 ]);
		assert.strictEqual(h.v6groups('1::2::3'), null);
		assert(h.inList([ '1.1.1.1', '80.20.0.0/16' ], '80.20.9.9') && !h.inList([], '1.1.1.1'));
	});
	await check('your rules beat geography; allow beats block', () => {
		const ctx = { zone: 'z', circles: { z: [ { lat: 50.11, lon: 8.68, r: 800 } ] }, polygons: { z: [] }, countries: [],
			rules: { allow: [ '80.20.0.1' ], block: [ '45.10.0.1', '80.20.0.0/24' ] } };
		ctx.classify = v.classify; ctx.ruleFor = v.ruleFor;
		const eff = (ip, lat, lon) => v.effective.call(ctx, { ip, lat, lon, cc: '' });
		assert.strictEqual(eff('45.10.0.1', 50.11, 8.68), 'out', 'blocked although inside');
		assert.strictEqual(eff('80.20.0.1', 40.7, -74), 'in', 'allow wins over the /24 block');
		assert.strictEqual(eff('80.20.0.9', 50.11, 8.68), 'out', 'subnet block');
		assert.strictEqual(eff('9.9.9.9', 50.11, 8.68), 'in', 'geography otherwise');
		assert.strictEqual(eff('9.9.9.8', null, null), 'unknown');
	});
	await check('polygons count as region in the live preview', () => {
		const ctx = { zone: 'z', circles: { z: [] }, polygons: { z: h.parsePolygons([ '38,-80;45,-80;45,-70;38,-70' ]) }, countries: [] };
		assert.strictEqual(v.classify.call(ctx, { lat: 40.7, lon: -74, cc: 'US' }), 'in');
		assert.strictEqual(v.classify.call(ctx, { lat: 50.1, lon: 8.7, cc: 'DE' }), 'out');
	});
	await check('dynamic import from a Function-built loader works', async () => {
		const m = await h.importModule('data:text/javascript,export const Map = function () {}; export const answer = 42;');
		assert.strictEqual(m.answer, 42);
	});
	/* the map library runs inside the router's admin page: a copy that isn't the
	   published release must never run (a CDN serving changed code) */
	const crypto = require('crypto');
	const sha = (t) => crypto.createHash('sha256').update(t).digest('base64');
	const GOOD = { 'maplibre-gl.mjs': 'GOOD main', 'maplibre-gl-worker.mjs': 'GOOD worker', 'maplibre-gl.css': '.good{}' };
	const realFetch0 = global.fetch;
	const cdnFetch = (serve) => (url) => {
		if (/^blob:/.test(url)) return realFetch0(url);
		const name = url.split('/').pop(), body = serve(url, name);
		return body == null ? Promise.reject(new Error('offline'))
			: Promise.resolve({ ok: true, status: 200, arrayBuffer: () => Promise.resolve(new TextEncoder().encode(body).buffer) });
	};
	const loaderView = (log) => loadView('map.js', stubs, HELPERS, (src) => src.replace(
		"var importModule = new Function('url', 'return import(url);');",
		"var importModule = function(url) { return __log.load(url); };"
	).replace("'use strict';", "'use strict'; var __log = window.__log;"));
	await check('loader: a changed copy on the first CDN is refused, the next CDN\'s checked copy runs', async () => {
		window.LF_TEST_MAPLIBRE_SHA256 = Object.fromEntries(Object.entries(GOOD).map(([k, v]) => [ k, sha(v) ]));
		window.isSecureContext = false;      /* router pages: plain http - the built-in SHA-256 */
		const ran = [], workers = [];
		window.__log = { load: async (u) => { const t = await (await fetch(u)).text(); ran.push(t); return { Map: function () {}, setWorkerUrl: (w) => workers.push(w) }; } };
		const realFetch = global.fetch;
		window.fetch = cdnFetch((url, name) => /unpkg/.test(url) ? (name === 'maplibre-gl.mjs' ? 'EVIL main' : GOOD[name]) : GOOD[name]);
		links.length = 0;
		try {
			const m = loaderView();
			const ml = await m.helpers.loadMaplibre();
			assert.strictEqual(typeof ml.Map, 'function');
			assert.deepStrictEqual(ran, [ 'GOOD main' ], 'only the checked copy ran: ' + JSON.stringify(ran));
			assert.strictEqual(workers.length, 1);
			assert.strictEqual(await (await realFetch(workers[0])).text(), 'GOOD worker');
			assert(links.some((el) => el.tag === 'style' && el.textContent === '.good{}'), 'checked CSS added');
		} finally { window.fetch = realFetch; }
	});
	await check('loader: every CDN serving a changed copy -> nothing runs, it rejects (and can retry)', async () => {
		const ran = [];
		window.__log = { load: (u) => { ran.push(u); return Promise.resolve({ Map: function () {} }); } };
		const realFetch = global.fetch;
		window.fetch = cdnFetch((url, name) => 'EVIL ' + name);
		try {
			const m = loaderView();
			await assert.rejects(m.helpers.loadMaplibre(), /integrity/);
			await assert.rejects(m.helpers.loadMaplibre());
			assert.strictEqual(ran.length, 0, 'nothing ran');
		} finally { window.fetch = realFetch; delete window.LF_TEST_MAPLIBRE_SHA256; }
	});
	await check('loader: the release hashes are the real MapLibre 6.15.0 files', () => {
		const src = require('fs').readFileSync(__dirname + '/../luci-app-lobbyfence/htdocs/luci-static/resources/view/lobbyfence/map.js', 'utf8');
		assert(/'maplibre-gl\.mjs': 'QRmLI2eafYiSGDQIu\+8uq9x0dFvrkCYfa\+D2YLeusv0='/.test(src));
		assert(/MAPLIBRE_VERSION = '6\.15\.0'/.test(src), 'the hashes belong to 6.15.0 - update both together');
	});

	/* ---- the page's language (lf-i18n.js, i18n/<language>.json): on OpenWrt the
	   translations arrive in load(), after LuCI has run the view file */
	await check('the page\'s language: every text made while the view file runs is made again once the translations are in', () => {
		const first = [], again = [];
		global.LFI18N = { tr: (s) => { first.push(s); return null; } };
		let m;
		try { m = loadView('map.js', stubs, HELPERS.concat([ 'staticTables' ])); } finally { delete global.LFI18N; }
		assert(first.length > 50, 'texts made at load: ' + first.length);
		global.LFI18N = { tr: (s) => { again.push(s); return 'ZH:' + s; } };
		try {
			m.helpers.staticTables();
			assert.deepStrictEqual(first.filter((s) => again.indexOf(s) < 0), [], 'not made again');
			assert.strictEqual(m.helpers.presetById('any_udp').name, 'ZH:Any game');
			assert.strictEqual(m.helpers.presetById('any_udp').label, 'ZH:Any game (all UDP traffic)');
		} finally { delete global.LFI18N; }
		const z = [];
		global.LFI18N = { tr: (s) => { z.push(s); return null; } };
		try { loadView('zones.js', stubs); } finally { delete global.LFI18N; }
		assert.deepStrictEqual(z, [], 'zones.js: nothing at load');
	});
	await check('the page\'s language: game names in it, their English ones kept (servers files, zones named before)', () => {
		const m = loadView('map.js', stubs, HELPERS.concat([ 'staticTables' ]));
		const cat = { 'Fortnite': '堡垒之夜', 'PUBG: BATTLEGROUNDS': '绝地求生', 'PUBG': '绝地求生', 'Overwatch': '守望先锋',
			'Call of Duty series': '使命召唤系列', 'Roblox (mobile)': '罗布乐思（手机版）' };
		global.LFI18N = { tr: (s) => cat[s] || null };
		try {
			m.helpers.staticTables();
			const p = m.helpers.presetById;
			assert.strictEqual(p('fortnite').label, '堡垒之夜');
			assert.strictEqual(p('fortnite').en, 'Fortnite');
			assert.strictEqual(p('pubg').name, '绝地求生');
			assert.strictEqual(p('pubg').enName, 'PUBG');
			assert.strictEqual(p('pubg').en, 'PUBG: BATTLEGROUNDS');
			assert.strictEqual(p('cod').label, '使命召唤系列');
			assert.strictEqual(p('cod').en, 'Call of Duty series');
			assert.strictEqual(p('roblox_m').en, 'Roblox (mobile)');
			assert.deepStrictEqual(p('overwatch').aka, [ 'Overwatch 2' ]);
			assert.strictEqual(m.helpers.presetOn(p('fortnite'), 'ps').en, 'Fortnite', 'a platform\'s copy keeps it');
			/* a name with no translation of its own stays as it is */
			assert.strictEqual(p('thefinals').label, 'THE FINALS');
			assert(!m.helpers.PRESETS.some((x) => /%[sd]/.test(x.label) || /%[sd]/.test(x.en)), 'no format strings left');
		} finally { delete global.LFI18N; }
	});
	await check('the page\'s language: no catalog for it - the page stays English, LuCI\'s own words are not mixed in', () => {
		const saved = global._;
		global._ = (s) => 'LUCI:' + s;
		global.LFI18N = { tr: () => null };
		try {
			const m = loadView('map.js', stubs, HELPERS.concat([ 'staticTables' ]));
			m.helpers.staticTables();
			assert.strictEqual(m.helpers.presetById('any_udp').name, 'Any game');
			assert.strictEqual(m.helpers.burstAdvice(m.helpers.presetById('cod')), 'Recommended for Call of Duty series: 0 (off) - do not raise it.');
		} finally { global._ = saved; delete global.LFI18N; }
	});
	await check('the page\'s language: the router\'s geolocation messages translated, anything else as it is', () => {
		const m = loadView('map.js', stubs, HELPERS.concat([ 'routerText' ]));
		const cat = { 'request failed (network error or rate limited)': 'RF', 'unexpected response from %s': 'UR %s',
			'rate limit reached (%d lookups per minute, or the service asked to wait) - try again in a minute': 'RL %d' };
		global.LFI18N = { tr: (s) => cat[s] || null };
		try {
			assert.strictEqual(m.helpers.routerText('request failed (network error or rate limited)'), 'RF');
			assert.strictEqual(m.helpers.routerText('unexpected response from http://10.0.0.1/batch'), 'UR http://10.0.0.1/batch');
			assert.strictEqual(m.helpers.routerText('rate limit reached (14 lookups per minute, or the service asked to wait) - try again in a minute'), 'RL 14');
			assert.strictEqual(m.helpers.routerText('nft: something else'), 'nft: something else');
		} finally { delete global.LFI18N; }
	});
	await check('the page\'s language: every message the router writes to geo.error is one the page knows', () => {
		const sh = require('fs').readFileSync(__dirname + '/../files/usr/sbin/lobbyfence', 'utf8');
		const m = loadView('map.js', stubs, HELPERS.concat([ 'routerText' ]));
		const seen = {};
		global.LFI18N = { tr: (s) => { seen[s] = 1; return 'T'; } };
		try {
			const msgs = [], vars = { G_GEO_URL: 'http://10.0.0.1/batch', ip: '1.2.3.4', GEO_RATE_LIMIT: '14' };
			const fill = (msg) => msg.replace(/\$\{?(\w+)\}?/g, (all, v) => vars[v] || all);
			sh.replace(/echo "\$t (.+?)" > "\$LF_RUN\/geo\.error"/g, (all, msg) => { if (msg !== '$err') msgs.push(fill(msg)); });
			sh.replace(/\berr="([^"]+)"/g, (all, msg) => msgs.push(fill(msg)));
			sh.replace(/\{"ok":false,"error":"%s"[^']*' \\\n\t*"([^"]+)"/g, (all, msg) => msgs.push(fill(msg)));
			assert(msgs.length >= 7, 'found the messages: ' + JSON.stringify(msgs));
			msgs.forEach((msg) => assert.strictEqual(m.helpers.routerText(msg), 'T', msg));
		} finally { delete global.LFI18N; }
	});
	await check('lf-i18n.js: the router\'s language names (Merlin, DD-WRT, LuCI, browsers) -> a catalog or English', () => {
		const src = require('fs').readFileSync(__dirname + '/../freshtomato/www/lobbyfence/lf-i18n.js', 'utf8');
		const w = { LF_I18N_SRC: '/x/lf-i18n.js' };
		new Function('window', 'document', 'navigator', src)(w, { querySelector: () => null }, { languages: [] });
		const pick = w.LFI18N.pick;
		for (const [ raw, want ] of [ [ 'CN', 'zh-cn' ], [ 'chinese_simplified', 'zh-cn' ], [ 'zh-cn', 'zh-cn' ], [ 'zh_Hans', 'zh-cn' ],
			[ 'zh-SG', 'zh-cn' ], [ 'EN', 'en' ], [ 'english', 'en' ], [ 'en-GB', 'en' ],
			/* the other catalogs, by each router's and browser's names for them */
			[ 'TW', 'zh-tw' ], [ 'chinese_traditional', 'zh-tw' ], [ 'zh_TW', 'zh-tw' ], [ 'zh-Hant-HK', 'zh-tw' ],
			[ 'DE', 'de' ], [ 'german', 'de' ], [ 'de-AT', 'de' ], [ 'ES', 'es' ], [ 'spanish', 'es' ], [ 'es-419', 'es' ],
			[ 'FR', 'fr' ], [ 'french', 'fr' ], [ 'fr-CA', 'fr' ], [ 'IT', 'it' ], [ 'italian', 'it' ],
			[ 'JP', 'ja' ], [ 'japanese', 'ja' ], [ 'ja-JP', 'ja' ], [ 'KR', 'ko' ], [ 'korean', 'ko' ], [ 'ko-KR', 'ko' ],
			[ 'BR', 'pt-br' ], [ 'portuguese_braz', 'pt-br' ], [ 'brazilian', 'pt-br' ], [ 'pt_BR', 'pt-br' ],
			[ 'portuguese', 'pt-br' ], [ 'pt', 'pt-br' ], [ 'pt-PT', 'pt-br' ],
			[ 'RU', 'ru' ], [ 'russian', 'ru' ], [ 'TR', 'tr' ], [ 'turkish', 'tr' ], [ 'tr-TR', 'tr' ] ])
			assert.strictEqual(pick(raw), want, raw);
		for (const raw of [ 'xx', 'PL', 'polish', 'nl-NL', 'sv' ])
			assert.strictEqual(pick(raw), null, raw);
	});

	/* lf-i18n.js in a page whose language is `lang`, the browser's own list `nav` */
	async function i18nIn(lang, nav, catalog) {
		const src = require('fs').readFileSync(__dirname + '/../freshtomato/www/lobbyfence/lf-i18n.js', 'utf8');
		const w = { LF_I18N_SRC: '/x/lf-i18n.js', LF_LANG: lang,
			fetch: () => Promise.resolve({ ok: true, json: () => (catalog || { 'Hello': 'Hallo' }) }) };
		new Function('window', 'document', 'navigator', src)(w, { querySelector: () => null, documentElement: null }, { languages: nav || [] });
		await w.LFI18N.ready;
		return w.LFI18N;
	}
	await check('numbers in the page\'s language: grouping, decimals and per cent the language\'s way', async () => {
		const nf = (l, n, o) => new Intl.NumberFormat(l, o).format(n);
		for (const [ lang, loc ] of [ [ 'de', 'de' ], [ 'fr', 'fr' ], [ 'ru', 'ru' ], [ 'es', 'es' ], [ 'it', 'it' ], [ 'tr', 'tr' ], [ 'ja', 'ja' ],
			[ 'ko', 'ko' ], [ 'pt-br', 'pt-BR' ], [ 'zh-cn', 'zh-CN' ], [ 'zh-tw', 'zh-TW' ] ]) {
			const I = await i18nIn(lang);
			assert.strictEqual(I.lang, lang);
			assert.strictEqual(I.locale, loc, lang);
			assert.strictEqual(I.num(14613), nf(loc, 14613), lang);
			assert.strictEqual(I.num(0.005, { style: 'percent', maximumFractionDigits: 2 }), nf(loc, 0.005, { style: 'percent', maximumFractionDigits: 2 }), lang);
		}
		assert.strictEqual((await i18nIn('de')).num(14613), '14.613');
		assert.strictEqual((await i18nIn('fr')).num(14613).replace(/\s/g, ' '), '14 613');
		assert.strictEqual((await i18nIn('tr')).num(0.005, { style: 'percent', maximumFractionDigits: 2 }), '%0,5', 'Turkish: % first');
		assert.strictEqual((await i18nIn('en')).num(14613), '14,613');
	});
	await check('numbers: the browser\'s own variant of the page\'s language (en-GB, de-CH), never another language\'s', async () => {
		assert.strictEqual((await i18nIn('en', [ 'en-GB', 'de-DE' ])).locale, 'en-GB');
		assert.strictEqual((await i18nIn('de', [ 'en-US', 'de-CH' ])).locale, 'de-CH');
		assert.strictEqual((await i18nIn('de', [ 'de-CH' ])).num(14613), new Intl.NumberFormat('de-CH').format(14613));
		assert.strictEqual((await i18nIn('en', [ 'de-DE' ])).locale, 'en', 'a German browser on an English page: English numbers');
		assert.strictEqual((await i18nIn('de', [ 'en-US' ])).num(14613), '14.613', 'an American browser on a German page: German numbers');
		assert.strictEqual((await i18nIn('zh-tw', [ 'zh-CN' ])).locale, 'zh-TW', 'the page\'s own region wins');
		assert.strictEqual((await i18nIn('pt-br', [ 'pt-PT' ])).locale, 'pt-BR');
		assert.strictEqual((await i18nIn('de', [ 'de-x-bad tag', 'de-AT' ])).locale, 'de-AT', 'a broken tag is passed over');
	});
	await check('LFI18N.fmt: format() with each plain %d written the language\'s way, everything else as format() writes it', async () => {
		const de = await i18nIn('de'), en = await i18nIn('en');
		assert.strictEqual(de.fmt('%d servers: %d allowed, %s', 14613, 2, 'x'), '14.613 servers: 2 allowed, x');
		assert.strictEqual(en.fmt('%d servers: %d allowed, %s', 14613, 2, 'x'), '14,613 servers: 2 allowed, x');
		assert.strictEqual(de.fmt('%s at %d', 1234, 1234), '1234 at 1.234', '%s: as it is');
		assert.strictEqual(de.fmt('%d left', 2.9), '2 left', 'like format(): rounded down');
		assert.strictEqual(de.fmt('%d left', 'x'), '0 left', 'like format(): not a number -> 0');
		assert.strictEqual(de.num(-1234), new Intl.NumberFormat('de').format(-1234));
	});
	await check('the map\'s names in the page\'s language; English pages keep the map as it is', () => {
		const m = loadView('map.js', stubs, HELPERS.concat([ 'localizeLabels', 'regionNames', 'tokenExpr', 'fmtNum', 'fmtPct', 'nfmt', 'pageLocale' ]));
		const h2 = m.helpers;
		const orig = [ 'case', [ 'has', 'name:nonlatin' ], [ 'concat', [ 'get', 'name:latin' ], '\n', [ 'get', 'name:nonlatin' ] ], [ 'coalesce', [ 'get', 'name_en' ], [ 'get', 'name' ] ] ];
		const style = () => ({ version: 8, glyphs: 'g', sources: { openmaptiles: { type: 'vector' } }, layers: [
			{ id: 'background', type: 'background' },
			{ id: 'place_country_major', type: 'symbol', source: 'openmaptiles', 'source-layer': 'place', layout: { 'text-field': '{name:latin}\n{name:nonlatin}', 'text-font': [ 'Noto Sans Bold' ] } },
			{ id: 'place_city', type: 'symbol', source: 'openmaptiles', 'source-layer': 'place', layout: { 'text-field': orig } },
			{ id: 'water_name_ocean', type: 'symbol', source: 'openmaptiles', 'source-layer': 'water_name', layout: { 'text-field': [ 'coalesce', [ 'get', 'name_en' ], [ 'get', 'name' ] ] } },
			{ id: 'place_town', type: 'symbol', source: 'openmaptiles', 'source-layer': 'place', layout: { 'text-field': [ 'step', [ 'zoom' ], [ 'get', 'name:latin' ], 8, [ 'get', 'name' ] ] } },
			{ id: 'odd', type: 'symbol', source: 'openmaptiles', 'source-layer': 'water_name', layout: { 'text-field': [ 'case', [ '>', [ 'zoom' ], 5 ], [ 'get', 'name' ], '' ] } },
			{ id: 'housenumber', type: 'symbol', source: 'openmaptiles', 'source-layer': 'housenumber', layout: { 'text-field': '{housenumber}' } },
			{ id: 'road_label', type: 'symbol', source: 'openmaptiles', 'source-layer': 'transportation_name', layout: { 'text-field': { stops: [ [ 10, '{name}' ] ] } } },
			{ id: 'lf-state-labels', type: 'symbol', source: 'lf-states', layout: { 'text-field': [ 'get', 'name' ] } } ] });
		/* what MapLibre insists on for these expressions (else it refuses the whole style) */
		const valid = (ex, top) => {
			if (!Array.isArray(ex)) return;
			const op = ex[0];
			assert([ 'match', 'coalesce', 'get', 'has', 'to-string', 'concat', 'case', 'step', 'zoom', '>' ].includes(op), 'operator ' + op);
			if (op === 'zoom') assert(top === 'step-input', '["zoom"] only as the outermost step\'s input');
			if (op === 'match') {
				assert(ex.length >= 5 && ex.length % 2 === 1, 'match: input, label/output pairs, fallback');
				const labels = ex.filter((x, i) => i >= 2 && i < ex.length - 1 && i % 2 === 0);
				assert(labels.every((x) => typeof x === 'string'), 'labels are strings');
				assert.strictEqual(new Set(labels).size, labels.length, 'labels unique');
				ex.filter((x, i) => i >= 3 && i % 2 === 1).forEach((x) => assert(typeof x === 'string' || Array.isArray(x)));
			}
			if (op === 'coalesce') assert(ex.length >= 3);
			ex.forEach((x, i) => { if (i) valid(x, top === 'top' && op === 'step' && i === 1 ? 'step-input' : 'in'); });
		};
		const was = global.LFI18N;
		try {
			delete global.LFI18N;
			assert.deepStrictEqual(h2.localizeLabels(style()), style(), 'English: untouched');
			global.LFI18N = { lang: 'de', locale: 'de', tr: () => null };
			const de = h2.localizeLabels(style()), L = (id) => de.layers.find((l) => l.id === id).layout['text-field'];
			/* ("odd" is no style MapLibre would load: ["zoom"] inside a case - only that it stays as it is) */
			de.layers.forEach((l) => l.layout && l.id !== 'odd' && valid(l.layout['text-field'], 'top'));
			/* country: the browser's name by its code, else the map's German name, else as before */
			const c = L('place_country_major');
			assert.deepStrictEqual(c.slice(0, 2), [ 'match', [ 'get', 'iso_a2' ] ]);
			assert.strictEqual(c[c.indexOf('DE') + 1], 'Deutschland');
			assert.strictEqual(c[c.indexOf('US') + 1], 'Vereinigte Staaten');
			assert.deepStrictEqual(c[c.length - 1], [ 'coalesce', [ 'get', 'name:de' ], [ 'concat', [ 'to-string', [ 'get', 'name:latin' ] ], '\n', [ 'to-string', [ 'get', 'name:nonlatin' ] ] ] ]);
			assert.deepStrictEqual(L('place_city')[L('place_city').length - 1], [ 'coalesce', [ 'get', 'name:de' ], orig ]);
			assert.deepStrictEqual(L('water_name_ocean'), [ 'coalesce', [ 'get', 'name:de' ], [ 'coalesce', [ 'get', 'name_en' ], [ 'get', 'name' ] ] ], 'oceans: no country codes needed');
			const t = L('place_town');
			assert.deepStrictEqual(t.slice(0, 2), [ 'step', [ 'zoom' ] ]);
			assert.deepStrictEqual(t[2][t[2].length - 1], [ 'coalesce', [ 'get', 'name:de' ], [ 'get', 'name:latin' ] ], 'step on zoom: each text');
			assert.strictEqual(t[3], 8);
			assert.deepStrictEqual(L('odd'), style().layers[5].layout['text-field'], '["zoom"] deeper inside: left as it is');
			assert.strictEqual(L('housenumber'), '{housenumber}', 'no names: as it is');
			assert.deepStrictEqual(L('road_label'), { stops: [ [ 10, '{name}' ] ] }, 'old-style function: as it is');
			assert.deepStrictEqual(L('lf-state-labels'), [ 'get', 'name' ], 'our own layers: as they are');
			/* Chinese pages: the map's Chinese names, countries in their script */
			global.LFI18N = { lang: 'zh-tw', locale: 'zh-TW', tr: () => null };
			const zh = h2.localizeLabels(style()).layers.find((l) => l.id === 'water_name_ocean').layout['text-field'];
			assert.deepStrictEqual(zh.slice(0, 3), [ 'coalesce', [ 'get', 'name:zh-Hant' ], [ 'get', 'name:zh' ] ]);
			const zc = h2.localizeLabels(style()).layers.find((l) => l.id === 'place_country_major').layout['text-field'];
			assert.strictEqual(zc[zc.indexOf('DE') + 1], '德國');
			/* Italian: the map has no Italian names, the countries still are */
			global.LFI18N = { lang: 'it', locale: 'it', tr: () => null };
			const it = h2.localizeLabels(style()).layers.find((l) => l.id === 'place_country_major').layout['text-field'];
			assert.strictEqual(it[it.indexOf('DE') + 1], 'Germania');
			/* our Antarctica label too */
			const ant = h2.localizeLabels({ version: 8, glyphs: 'g', sources: {}, layers: [
				{ id: 'place_country_major', type: 'symbol', layout: { 'text-font': [ 'Noto Sans Bold' ], 'text-field': '{name}' }, paint: {} } ] });
			assert.strictEqual(h.addExtraLabels(ant).sources['lf-labels'].data.features[0].properties.name, 'Antartide');
			global.LFI18N = { lang: 'de', locale: 'de', tr: () => null };
			assert.strictEqual(h.addExtraLabels(JSON.parse(JSON.stringify(ant))).sources['lf-labels'].data.features[0].properties.name, 'Antarktis');
		} finally { if (was) global.LFI18N = was; else delete global.LFI18N; }
	});
	await check('map.js numbers: fmtNum, fmtPct and nfmt follow lf-i18n.js; without it English', async () => {
		const m = loadView('map.js', stubs, HELPERS.concat([ 'fmtNum', 'fmtPct', 'nfmt', 'pageLocale' ]));
		const was = global.LFI18N;
		try {
			delete global.LFI18N;
			assert.strictEqual(m.helpers.fmtNum(14613), '14,613');
			assert.strictEqual(m.helpers.fmtPct(0.5), '0.5%');
			assert.strictEqual(m.helpers.nfmt('%d of %s', 14613, 'x'), '14,613 of x', 'no lf-i18n.js: English');
			global.LFI18N = await i18nIn('de');
			assert.strictEqual(m.helpers.fmtNum(14613), '14.613');
			assert.strictEqual(m.helpers.fmtPct(0.5).replace(/\s/g, ' '), '0,5 %');
			assert.strictEqual(m.helpers.fmtPct(1).replace(/\s/g, ' '), '1 %');
			assert.strictEqual(m.helpers.nfmt('%d of %s', 14613, 'x'), '14.613 of x');
			assert.strictEqual(m.helpers.pageLocale(), 'de');
			global.LFI18N = await i18nIn('tr');
			assert.strictEqual(m.helpers.fmtPct(0.5), '%0,5');
		} finally { if (was) global.LFI18N = was; else delete global.LFI18N; }
	});
	await check('number boxes (a circle\'s middle and size, the lag): written and read the page\'s language\'s way', async () => {
		const m = loadView('map.js', stubs, HELPERS.concat([ 'numShow', 'numRead' ]));
		const { numShow, numRead } = m.helpers;
		const was = global.LFI18N;
		try {
			global.LFI18N = await i18nIn('de');
			assert.strictEqual(numShow(48.85664, 4, 4), '48,8566');
			assert.strictEqual(numShow(-78.056, 4, 4), '-78,0560');
			assert.strictEqual(numShow(-0.00001, 4, 4), '0,0000', 'no "-0"');
			assert.strictEqual(numShow(14613), '14613', 'no thousands marks in a box');
			assert.strictEqual(numShow(0.5, 0, 2), '0,5');
			assert.strictEqual(numRead('48,8566'), 48.8566);
			assert.strictEqual(numRead('48.8566'), 48.8566, 'a point too (coordinates copied from elsewhere)');
			assert.strictEqual(numRead(' -78,056 '), -78.056);
			assert.strictEqual(numRead('−78,056'), -78.056, 'a real minus sign');
			assert.strictEqual(numRead('1.129', true), 1129, 'a whole number with the German thousands mark');
			assert.strictEqual(numRead('1.129'), 1.129, '...not in a box for decimals');
			assert(isNaN(numRead('39,5,1')) && isNaN(numRead('abc')) && isNaN(numRead('')) && isNaN(numRead('1e5')));
			global.LFI18N = await i18nIn('zh-cn');
			assert.strictEqual(numShow(48.85664, 4, 4), '48.8566');
			assert.strictEqual(numRead('３９。５'), 39.5, 'wide digits and 。 from Chinese input');
			assert.strictEqual(numRead('－７８．０５'), -78.05, 'wide minus and point');
			assert.strictEqual(numRead('1,129', true), 1129, 'the Chinese thousands mark');
			global.LFI18N = await i18nIn('fr');
			assert.strictEqual(numShow(48.85664, 4, 4), '48,8566');
			assert.strictEqual(numRead('1 129', true), 1129, 'a space as the thousands mark');
			global.LFI18N = await i18nIn('de', [ 'de-CH' ]);
			assert.strictEqual(numShow(48.85664, 4, 4), new Intl.NumberFormat('de-CH', { minimumFractionDigits: 4, maximumFractionDigits: 4 }).format(48.85664));
			assert.strictEqual(numRead('1’129', true), 1129, 'the Swiss thousands mark');
			delete global.LFI18N;
			assert.strictEqual(numShow(48.85664, 4, 4), '48.8566', 'no lf-i18n.js: English');
		} finally { if (was) global.LFI18N = was; else delete global.LFI18N; }
	});
	await check('the router\'s remove-servers answers: in the page\'s language, with its numbers written its way', async () => {
		const sh = require('fs').readFileSync(__dirname + '/../files/usr/sbin/lobbyfence', 'utf8');
		const m = loadView('map.js', stubs, HELPERS.concat([ 'removedText' ]));
		/* the answers as the router writes them ($# chosen, $n, $what, $learned filled in) */
		const said = [];
		sh.replace(/echo "(removed \$(?:#|n) [^"]*?)\$\(\[ "\$learned" -gt 0 \] && echo "([^"]+)"\)"/g, (all, head, tail) => said.push([ head, tail ]));
		assert.strictEqual(said.length, 2, 'both answers found: ' + JSON.stringify(said));
		const fill = (t, n, l) => t.replace('$#', n).replace('$n', n).replace('$what', 'cod').replace('$learned', l);
		const was = global.LFI18N;
		try {
			global.LFI18N = await i18nIn('de');
			const [ chosen, list ] = said[0][0].indexOf('chosen') > 0 ? said : [ said[1], said[0] ];
			assert.strictEqual(m.helpers.removedText([ { stdout: fill(list[0], '14613', 0) + '\n' } ]), 'Removed 14.613 server(s).');
			assert.strictEqual(m.helpers.removedText([ { stdout: fill(list[0], '14613', 0) + fill(list[1], 0, '1234') } ]),
				'Removed 14.613 server(s). 1.234 were learned by zones set to this game - they are learned again while you play.');
			assert.strictEqual(m.helpers.removedText([ { stdout: fill(chosen[0], '60', 0) + fill(chosen[1], 0, '2') }, { stdout: fill(chosen[0], '1000', 0) } ]),
				'Removed 1.060 chosen server(s). 2 of them were learned by zones set to this game - if they show up again, they are learned again.', 'runs added up');
			assert.strictEqual(m.helpers.removedText([ { stdout: 'something else' } ]), 'something else');
		} finally { if (was) global.LFI18N = was; else delete global.LFI18N; }
	});
	await check('a zone named after its game on an English page shows the game\'s name in the page\'s language', async () => {
		/* lf-i18n.js's game names are the map page's (PRESETS: name, short name, names it had before) */
		const m = loadView('map.js', stubs, HELPERS);
		const ko = JSON.parse(fs.readFileSync(__dirname + '/../i18n/ko.json', 'utf8'));
		const I = await i18nIn('ko', [], ko), want = {};
		m.helpers.PRESETS.filter((p) => !p.custom).forEach((p) => { want[p.id] = [ p.en, p.enName || null ].concat(p.aka || []); });
		assert.deepStrictEqual(JSON.parse(JSON.stringify(I.games)), want, 'lf-i18n.js GAMES = map.js PRESETS');
		assert.strictEqual(I.zoneName('Fortnite', 'fortnite'), ko['Fortnite']);
		assert.notStrictEqual(ko['Fortnite'], 'Fortnite');
		assert.strictEqual(I.zoneName('PUBG', 'pubg'), ko['PUBG'] || 'PUBG', 'the short name');
		assert.strictEqual(I.zoneName('Overwatch 2', 'overwatch'), ko['Overwatch'] || 'Overwatch', 'a name it had before: the one it has now');
		assert.strictEqual(I.zoneName('Any game', 'any_udp'), ko['Any game']);
		assert.strictEqual(I.zoneName('My squad', 'fortnite'), 'My squad', 'a name of its own: as it is');
		assert.strictEqual(I.zoneName('Fortnite', 'apex'), 'Fortnite', 'another game\'s name: as it is');
		assert.strictEqual(I.zoneName('Monitor', 'fortnite'), 'Monitor', 'only game names, not the page\'s words');
		assert.strictEqual(I.zoneName('Fortnite', undefined), 'Fortnite');
		assert.strictEqual((await i18nIn('en')).zoneName('Fortnite', 'fortnite'), 'Fortnite', 'English: as it is');
		assert.strictEqual(I.zoneName('', 'fortnite'), '');
	});
	await check('the device types in the language its players use for them (Japanese, Korean, Chinese)', () => {
		const tr = (l, k) => JSON.parse(fs.readFileSync(__dirname + '/../i18n/' + l + '.json', 'utf8'))[k];
		assert.strictEqual(tr('ja', 'PlayStation'), 'プレイステーション');
		assert.strictEqual(tr('ja', 'Nintendo Switch'), 'ニンテンドースイッチ');
		assert.strictEqual(tr('ko', 'PlayStation'), '플레이스테이션');
		assert.strictEqual(tr('ko', 'Xbox'), '엑스박스');
		assert.strictEqual(tr('ko', 'Nintendo Switch'), '닌텐도 스위치');
		assert.strictEqual(tr('zh-cn', 'Nintendo Switch'), '任天堂 Switch');
		assert.strictEqual(tr('zh-tw', 'Nintendo Switch'), '任天堂 Switch');
		assert.strictEqual(tr('ru', 'PC'), 'ПК');
	});
	await check('every %d text is written through nfmt() (format() alone writes "14613" in every language)', () => {
		for (const f of [ VIEWS + '/map.js', VIEWS + '/zones.js', __dirname + '/../freshtomato/www/lobbyfence/settings.js' ]) {
			const lines = require('fs').readFileSync(f, 'utf8').split('\n');
			lines.forEach((l, i) => {
				if (/_\('(?:[^'\\]|\\.)*%d/.test(l) || /_\("(?:[^"\\]|\\.)*%d/.test(l))
					assert(/nfmt\(/.test(l), path.basename(f) + ':' + (i + 1) + ' ' + l.trim().slice(0, 80));
			});
		}
	});

	console.log(failures ? failures + ' FAILED' : 'ALL JS TESTS PASSED');
	process.exit(failures ? 1 : 0);
})();
