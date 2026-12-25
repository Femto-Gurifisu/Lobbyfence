"""Linux 4.9 to 6.17 leave connections out of /proc/net/nf_conntrack now and then: one for every
expired connection met while the list is read. The map's "in use now" and the packets under
"Ports seen" must not notice - nor that the router has been up for a month (more milliseconds
than BusyBox awk's %d can say). Run: python3 tests/list_gaps_test.py [busybox [package-root [backend ...]]]"""
import json, os, shutil, subprocess, sys, tempfile
from pathlib import Path

bb = str(Path(shutil.which(sys.argv[1] if len(sys.argv) > 1 else 'busybox')).resolve())
root = Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else Path(__file__).resolve().parents[1]
core, marker, _ = (root / 'files/usr/sbin/lobbyfence').read_text('utf8').partition('\ncmd="$1";')
assert marker
PS, MATCH, PING, OTHER = '192.168.1.50', '45.10.0.1', '80.20.0.1', '61.0.0.9'
FIXTURE = r'''
load_config() { G_ENABLED=1; ZONES_ON=game; ZONES=game; G_INTERVAL=20; }
zone_load() { Z_BURST=0; Z_PROTO=udp; Z_LPORT=""; Z_RPORT="26500-26599"; Z_PORT=""; Z_GPORTS=""; Z_GROUPS=""; }
counters_load() { COUNTERS=""; }
now() { echo $((1700000000 + sec)); }
fw_v6() { return 1; }
IPSET="$PWD/ipset"; NFT="$PWD/nft"; LF_CONNTRACK="$PWD/list"
LF_STATE="$PWD/state"
load_config; zone_load
'''
def line(server, port, packets, sport=5000, left=175):
    return (f'ipv4     2 udp      17 {left} src={PS} dst={server} sport={sport} dport={port} packets={packets} bytes={packets * 90} '
            f'src={server} dst=203.0.113.9 sport={port} dport={sport} packets={packets} bytes={packets * 90} [ASSURED] mark=0 zone=0 use=2\n')

class Router:
    def __init__(self, fw, up=0):
        self.fw, self.up, self.tmp = fw, up, tempfile.TemporaryDirectory(); w = self.w = Path(self.tmp.name)
        for d in ('run', 'state'): (w / d).mkdir()
        (w / 'empty').touch(); (w / 'run/game.dev').write_text(PS + '\n')
        for tool in ('ipset', 'nft'):
            (w / tool).write_text(f'#!{bb} sh\n[ "$2" = -n ] && exit 0\ncase "$*" in *_now4*) cat "{w}/now.{tool}";; esac\n'); (w / tool).chmod(0o755)
        (w / 'bin').mkdir()
        for a in APPLETS: (w / 'bin' / a).symlink_to(bb)
        self.env = dict(os.environ, PATH=str(w / 'bin'), LF_PROC_UPTIME=str(w / 'uptime'), LF_FW=fw, LF_FUNCTIONS=str(w / 'empty'), LF_RUN=str(w / 'run'), LF_SHARE=str(root / 'files/usr/share/lobbyfence'))
    def run(self, cmd, sec, conns, ages=()):
        self.w.joinpath('list').write_text(''.join(conns))
        self.w.joinpath('now.ipset').write_text('Name: now4\nType: hash:ip\nMembers:\n' + ''.join(f'{ip} timeout {15 - a}\n' for ip, a in ages))
        # (nft on a kernel without counters in sets: GL.iNet's firmware 4.x)
        self.w.joinpath('now.nft').write_text('table inet lobbyfence {\n\tset z_game_now4 {\n\t\telements = { ' + ', '.join(f'{ip} expires {15 - a}s' for ip, a in ages) + ' }\n\t}\n}\n' if ages else '')
        self.w.joinpath('uptime').write_text(f'{self.up + sec}.25 1.00\n')
        self.w.joinpath('x.sh').write_text(core + FIXTURE + f'sec={sec}\n{cmd}\n')
        r = subprocess.run([bb, 'sh', 'x.sh'], cwd=self.w, env=self.env, text=True, capture_output=True, timeout=60)
        assert r.returncode == 0 and not r.stderr.strip(), (self.fw, r.returncode, r.stderr[-400:])
        return r.stdout
    def live(self, sec, conns, ages):
        return json.loads(self.run('do_live', sec, conns, ages))['zones']['game']['rate']
    def pass_(self, sec, conns):
        self.run('tally_ports game "$(now)"', sec, conns)
    def ports(self):
        out = subprocess.run([bb, 'awk', '{ print $1, $3, $7 }', str(self.w / 'state/game.ports')], text=True, capture_output=True).stdout
        return {l.split()[0]: tuple(map(int, l.split()[1:])) for l in out.splitlines()}

APPLETS = [a for a in subprocess.run([bb, '--list'], text=True, capture_output=True).stdout.split() if '/' not in a and a != 'logger']
fails = 0
def t(name, ok, got):
    global fails
    print(('PASS: ' if ok else 'FAIL: ') + name + ('' if ok else f' (got {got})')); fails += not ok

used = lambda r: r is not None and (r >= 1)          # what the map shows as in use (a known rate)
for fw, up in [(f, u) for f in sys.argv[3:] or ['ipt', 'merlin', 'ddwrt', 'unifi', 'nft'] for u in (0, 30 * 86400)]:
    # the map's question every 5 s: a match on two connections (30 + 10 packets a second), a server pinged every 5 s
    r = Router(fw, up); seen = []; day = ', up for 30 days' if up else ''
    gone = {3: {'ping'}, 5: {'match'}, 6: {'voice'}, 8: {'ping'}, 9: {'ping', 'match', 'voice'}, 11: {'voice'}}
    for k in range(1, 14):
        s = 100 + 5 * k
        c = {'match': line(MATCH, 26512, 150 * k), 'voice': line(MATCH, 26513, 50 * k, 5001), 'ping': line(PING, 26530, 400 + k)}
        seen.append(r.live(s, [v for n, v in c.items() if n not in gone.get(k, ())], [(MATCH, 0), (PING, 1)]))
    m, p = [x.get(MATCH) for x in seen][1:], [x.get(PING) for x in seen][1:]
    t(f'{fw}{day}: the match stays in use while the list leaves its connections out', all(used(x) for x in m), m)
    t(f'{fw}{day}: a server that is only pinged never looks used (nor unknown, which shows it for a moment)', all(0 <= x < 1 for x in p), p)
    # a connection really ended and a new, smaller one took its place: soon measured on its own
    late = [r.live(170 + 5 * k, [line(MATCH, 26515, 160 * k, 5002)], [(MATCH, 0)])[MATCH] for k in range(1, 9)]
    t(f'{fw}{day}: ... and a new connection with fewer packets is measured by itself after 20 s at most', all(abs(x - 32) < 1 for x in late[-3:]), late)
    if up: continue

    # Ports seen, a pass every 20 s: 30 packets a second for 5 minutes, then the match is over and its connection still listed for 2 minutes
    r = Router(fw); sent = lambda k: 600 * min(k, 15)
    for k in range(1, 22):
        c = [] if k in (4, 9, 10, 16, 18) else [line(MATCH, 26512, sent(k), left=175 if k <= 15 else 175 - 20 * (k - 15))]
        if k not in (7, 12): c.append(line(OTHER, 26599, 3 * k, 5009))
        r.pass_(100 + 20 * k, c)
    got = r.ports()
    t(f'{fw}: Ports seen adds up what was sent, once', got.get('udp/26512') == (9000, 9000) and got.get('udp/26599') == (63, 63), got)
    kept = (r.w / 'run/game.ctlast').read_text().count('\n')
    for k in range(22, 40): r.pass_(100 + 20 * k, [line(OTHER, 26599, 70, 5009)])
    left = (r.w / 'run/game.ctlast').read_text().count('\n')
    t(f'{fw}: ... and forgets a connection that ended', kept == 2 and left == 1, (kept, left))
print('list gaps:', 'all passed' if not fails else f'{fails} FAILED'); sys.exit(bool(fails))
