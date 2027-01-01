#!/usr/bin/env python3
"""A stand-in for RouterOS, as far as LobbyFence uses it: the API (port 8728) with the
firewall's filter rules and address lists, the connection list, neighbours, DHCP leases,
routes and the log. The rules and lists are put into the kernel of the network namespace
it runs in (iptables and ipset), so real packets go through them.

  usage: fake_ros.py <address> <port> <folder> [--lag] [--no-v6]

In the folder: password (what "lobbyfence" signs in with), leases (lines "mac ip name"),
log (what was written to the router's log), logins, calls (every command that changed
something), seed (user's own rules, one "name=value<tab>..." a line, put in at the start;
"6 " in front: IPv6). --lag: what the rules put into a list shows up 1.2 s later, and the
time shown for an entry is only looked at again when it has run out - as on RouterOS 7.23
(measured on a hAP ax3).

What was checked on the real one: 15 numbers in a port list at most; an address can be in
a list only once; "dynamic=yes"; 0.0.0.0/0 in a list; setting an entry's time; a jump to a
chain without rules; how the values are written."""
import ipaddress
import os
import re
import socket
import struct
import subprocess
import sys
import threading
import time

FILTER_ARGS = set('''action address-list address-list-timeout chain comment connection-bytes connection-limit connection-mark
 connection-nat-state connection-rate connection-state connection-type content copy-from disabled dscp dst-address dst-address-list
 dst-address-type dst-limit dst-port fragment hotspot icmp-options in-bridge-port in-bridge-port-list in-interface in-interface-list
 ingress-priority ipsec-policy ipv4-options jump-target layer7-protocol limit log log-prefix nth out-bridge-port out-bridge-port-list
 out-interface out-interface-list p2p packet-mark packet-size per-connection-classifier place-before port priority protocol psd random
 realm reject-with routing-mark src-address src-address-list src-address-type src-mac-address src-port tcp-flags tcp-mss time tls-host
 tos ttl'''.split())
LIST_ARGS = {'address', 'comment', 'copy-from', 'disabled', 'dynamic', 'list', 'timeout'}
FAST = '0x5fa5'

W = None
COMMENT = ['LobbyFence - its page: http://172.31.77.2/#t=old']
LAG = False
V6 = True
LOCK = threading.RLock()


class Trap(Exception):
    pass


def secs(t):
    """RouterOS's times -> seconds"""
    if re.fullmatch(r'\d+', t):
        return int(t)
    m = re.fullmatch(r'(?:(\d+)w)?(?:(\d+)d)?(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s)?', t)
    if not t or not m:
        m2 = re.fullmatch(r'(?:(\d+)d)?(\d+):(\d+):(\d+)', t)
        if not m2:
            raise Trap('invalid value for argument timeout')
        d, h, mi, s = (int(x or 0) for x in m2.groups())
        return d * 86400 + h * 3600 + mi * 60 + s
    w, d, h, mi, s = (int(x or 0) for x in m.groups())
    return ((w * 7 + d) * 24 + h) * 3600 + mi * 60 + s


def show(t):
    t = int(t)
    o = ''
    for u, n in (('w', 604800), ('d', 86400), ('h', 3600), ('m', 60), ('s', 1)):
        if t >= n:
            o += '%d%s' % (t // n, u)
            t %= n
    return o or '0s'


def run(cmd, inp=None, check=True):
    r = subprocess.run(cmd, input=inp, capture_output=True, text=True)
    if check and r.returncode:
        sys.stderr.write('%s: %s\n%s\n' % (' '.join(cmd), r.stderr.strip(), (inp or '')[-1500:]))
    return r


class Ipset:
    """one ipset program for all the small commands (a program for each took minutes with thousands of addresses)"""
    def __init__(self):
        self.p = subprocess.Popen(['stdbuf', '-o0', 'ipset', '-exist', '-'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        self.wait()

    def wait(self):
        o = b''
        while not o.endswith(b'ipset> '):
            c = os.read(self.p.stdout.fileno(), 65536)
            if not c:
                raise SystemExit('fake_ros: ipset ended: %r' % o)
            o += c
        return o

    def do(self, line):
        self.p.stdin.write(line.encode() + b'\n')
        self.p.stdin.flush()
        o = self.wait()
        if len(o) > 7:
            sys.stderr.write('ipset %s: %s\n' % (line, o.decode()))


IPSET = None


class Family:
    """one family's filter table and lists"""
    def __init__(self, fam):
        self.fam = fam
        self.rules = []          # {'.id', 'chain', ..., '_n': packets counted before the last rewrite}
        self.next = 1
        self.sets = {}           # list name -> set name
        self.entries = {}        # (list, address) -> {'.id', 'dynamic', 'seen', 'shown', 'gone'}
        self.ipt = '/usr/sbin/ip6tables-legacy' if fam == 6 else '/usr/sbin/iptables-legacy'
        # (a test machine without IPv6: that family's rules and lists are only written down)
        self.live = subprocess.run([self.ipt, '-S'], capture_output=True).returncode == 0
        self.mem = {}            # (set, address) -> when it runs out (0: never), without a kernel

    def id(self):
        self.next += 1
        return '*%X' % self.next

    # ---- lists: the kernel's sets are the truth
    def set_of(self, name):
        if name not in self.sets:
            s = 'r%d_%d' % (self.fam, len(self.sets) + 1)
            self.sets[name] = s
            if self.live:
                IPSET.do('create %s hash:net family %s timeout 0 maxelem 262144' % (s, 'inet6' if self.fam == 6 else 'inet'))
        return self.sets[name]

    def norm(self, a):
        try:
            if '-' in a:
                x, y = a.split('-')
                return '%s-%s' % (ipaddress.ip_address(x), ipaddress.ip_address(y))
            n = ipaddress.ip_network(a, strict=False)
        except ValueError:
            raise Trap('invalid value for argument address:\n    invalid value of mask, should be between 0..32 and/or hosts part should not be set')
        if n.version != self.fam:
            raise Trap('invalid value for argument address')
        if n.prefixlen == n.max_prefixlen:
            # (IPv6: a single one is shown with its length)
            return str(n.network_address) + ('/128' if self.fam == 6 else '')
        return str(n)

    def parts(self, a):
        if a == '0.0.0.0/0':
            return ['0.0.0.0/1', '128.0.0.0/1']
        if a == '::/0':
            return ['::/1', '8000::/1']
        return [a]

    def put(self, s, p, t):
        if self.live:
            IPSET.do('add %s %s timeout %d' % (s, p, t))
        else:
            self.mem[s, p] = time.time() + t if t else 0

    def drop(self, s, p):
        if self.live:
            IPSET.do('del %s %s' % (s, p))
        else:
            self.mem.pop((s, p), None)

    def kernel(self):
        """(list, address) -> seconds left (0: for good), as the kernel has it"""
        names = {s: n for n, s in self.sets.items()}
        o = {}
        if not self.live:
            for (s, p), t in self.mem.items():
                if p not in ('128.0.0.0/1', '8000::/1') and (not t or t > time.time()):
                    o[names[s], {'0.0.0.0/1': '0.0.0.0/0', '::/1': '::/0'}.get(p, p)] = int(t - time.time()) if t else 0
            return o
        if not names:
            return o
        for line in run(['ipset', 'save']).stdout.splitlines():
            w = line.split()
            if w[0] == 'add' and w[1] in names:
                a = w[2]
                if a in ('128.0.0.0/1', '8000::/1'):
                    continue
                a = {'0.0.0.0/1': '0.0.0.0/0', '::/1': '::/0'}.get(a, a)
                if self.fam == 6 and '/' not in a:
                    a += '/128'
                o[names[w[1]], a] = int(w[w.index('timeout') + 1]) if 'timeout' in w else 0
        return o

    def sync(self):
        """the entries as RouterOS shows them (what rules added, what has run out)"""
        k = self.kernel()
        now = time.time()
        for key, left in k.items():
            e = self.entries.get(key)
            if not e:
                e = self.entries[key] = {'.id': self.id(), 'dynamic': True, 'at': now + (1.2 if LAG else 0), 'shown': now + left if left else 0}
            if left and (not LAG or now > e['shown'] + 2.5 or not e['shown']):
                e['shown'] = now + left
            e.pop('gone', None)
        for key in [x for x in self.entries if x not in k]:
            e = self.entries[key]
            e.setdefault('gone', now)
            if not LAG or now > e['gone'] + 2.5:
                del self.entries[key]

    def list_rows(self):
        self.sync()
        now = time.time()
        for (name, a), e in list(self.entries.items()):
            if e['at'] > now:
                continue
            r = {'.id': e['.id'], 'list': name, 'address': a, 'dynamic': 'true' if e['dynamic'] else 'false', 'disabled': 'false', 'creation-time': '2026-12-28 12:00:00'}
            if e['shown']:
                r['timeout'] = show(max(0, e['shown'] - now))
            if e.get('comment'):
                r['comment'] = e['comment']
            yield r

    def list_add(self, a):
        bad = set(a) - LIST_ARGS
        if bad:
            raise Trap('unknown parameter ' + sorted(bad)[0])
        if not a.get('list') or 'address' not in a:
            raise Trap('missing value(s) of argument(s) %s' % ('address' if 'list' in a else 'list'))
        ad = self.norm(a['address'])
        if (a['list'], ad) in self.entries and 'gone' not in self.entries[a['list'], ad]:
            raise Trap('failure: already have such entry')
        t = secs(a['timeout']) if 'timeout' in a else 0
        s = self.set_of(a['list'])
        for p in self.parts(ad):
            self.put(s, p, t)
        now = time.time()
        i = self.id()
        self.entries[a['list'], ad] = {'.id': i, 'dynamic': bool(t) or a.get('dynamic') in ('yes', 'true'), 'at': 0, 'shown': now + t if t else 0, 'comment': a.get('comment', '')}
        return i

    def list_ids(self, ids):
        by = {e['.id']: k for k, e in self.entries.items() if ',' in ids or e['.id'] == ids}
        for i in ids.split(','):
            if i not in by:
                raise Trap('no such item')
            yield by[i]

    def list_remove(self, ids):
        self.sync()
        for name, a in list(self.list_ids(ids)):
            for p in self.parts(a):
                self.drop(self.sets[name], p)
            self.entries.pop((name, a), None)

    def list_set(self, a):
        self.sync()
        for name, ad in list(self.list_ids(a.get('.id') or a.get('numbers') or '')):
            if 'timeout' in a:
                t = secs(a['timeout'])
                for p in self.parts(ad):
                    self.put(self.sets[name], p, t)
                self.entries[name, ad].update(shown=time.time() + t, dynamic=True)

    # ---- filter rules -> iptables
    def counts(self):
        """packets of each rule since the last rewrite"""
        o = {}
        if not self.live:
            return o
        for line in run([self.ipt + '-save', '-c', '-t', 'filter']).stdout.splitlines():
            m = re.match(r'\[(\d+):\d+\] -A .*--comment "?(\*[0-9A-F]+)"?', line)
            if m:
                o[m.group(2)] = max(o.get(m.group(2), 0), int(m.group(1)))
        return o

    def ports(self, v, what):
        n = 0
        for p in v.split(','):
            m = re.fullmatch(r'(\d+)(?:-(\d+))?', p)
            if not m or int(m.group(1)) > 65535 or (m.group(2) and not int(m.group(1)) <= int(m.group(2)) <= 65535):
                raise Trap('invalid value for argument ' + what)
            n += 2 if m.group(2) else 1
        if n > 15:
            raise Trap('failure: no more than 15 distinct numbers in %s ' % what)
        return v.replace('-', ':')

    def check_rule(self, r):
        bad = set(r) - FILTER_ARGS - {'.id'}
        if bad:
            raise Trap('unknown parameter ' + sorted(bad)[0])
        if not r.get('chain'):
            raise Trap('missing value(s) of argument(s) chain')
        for k in ('dst-port', 'src-port', 'port'):
            if k in r:
                self.ports(r[k], k)
                if r.get('protocol') not in ('tcp', 'udp'):
                    raise Trap('failure: ports can be specified if proto is tcp,udp,udp-lite,dccp,sctp')
        if r.get('action') == 'jump' and not r.get('jump-target'):
            raise Trap('failure: jump target should be specified')
        if 'address-list-timeout' in r and r['address-list-timeout'] not in ('none-dynamic', 'none-static'):
            secs(r['address-list-timeout'])
        if 'src-mac-address' in r and not re.fullmatch(r'!?([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}', r['src-mac-address']):
            raise Trap('invalid value for argument src-mac-address')
        if 'limit' in r and not re.fullmatch(r'\d+(/\d*[smhd]?\d*[smhd]?)?,\d+:(packet|bit)', r['limit']):
            raise Trap('invalid value for argument limit')
        for s in r.get('connection-state', 'new').lstrip('!').split(','):
            if s not in ('new', 'established', 'related', 'invalid', 'untracked'):
                raise Trap('input does not match any value of connection-state')

    def iptables(self, r):
        """one rule's lines (its id in the first one's comment, which counts)"""
        c = {'forward': 'FORWARD', 'input': 'INPUT', 'output': 'OUTPUT'}.get(r['chain'], r['chain'])
        m = ''
        if 'protocol' in r:
            m += ' -p ' + ('icmpv6' if r['protocol'] == 'icmpv6' else r['protocol'])
        for k, o in (('src-address', '-s'), ('dst-address', '-d')):
            if k in r:
                m += (' ! %s %s' % (o, r[k][1:])) if r[k][0] == '!' else ' %s %s' % (o, r[k])
        for k, o in (('src-address-list', 'src'), ('dst-address-list', 'dst')):
            if k in r:
                neg = r[k][0] == '!'
                m += ' -m set%s --match-set %s %s' % (' !' if neg else '', self.set_of(r[k].lstrip('!')), o)
        for k, o in (('src-port', '--sports'), ('dst-port', '--dports'), ('port', '--ports')):
            if k in r:
                m += ' -m multiport %s %s' % (o, self.ports(r[k], k))
        if 'src-mac-address' in r:
            m += ' -m mac --mac-source ' + r['src-mac-address']
        if 'connection-state' in r:
            m += ' -m conntrack --ctstate ' + r['connection-state'].upper()
        if 'in-interface' in r:
            m += ' -i ' + r['in-interface']
        if 'in-interface-list' in r:
            # (RouterOS's two lists: WAN has the internet side alone, LAN the bridge alone - a container is in neither)
            i = {'WAN': os.environ.get('LF_FAKE_WAN', 'rw'), 'LAN': os.environ.get('LF_FAKE_LAN', 'rl')}[r['in-interface-list'].lstrip('!')]
            m += ' ! -i ' + i if r['in-interface-list'][0] == '!' else ' -i ' + i
        if 'connection-nat-state' in r:
            m += ' -m conntrack%s --ctstate DNAT' % (' !' if r['connection-nat-state'][0] == '!' else '')
        if 'limit' in r:
            rate, burst = re.match(r'(.*),(\d+):packet', r['limit']).groups()
            n, _, per = rate.partition('/')
            per = secs(per if not per or per[0].isdigit() else '1' + per) if per else 1
            # (iptables counts in packets a second, minute, hour or day; RouterOS lets one more
            # through at once than its burst says - measured)
            m += ' -m limit --limit %d/hour --limit-burst %d' % (max(1, int(n) * 3600 // per), int(burst) + 1)
        t = r.get('action', 'accept')
        to = r.get('address-list-timeout', 'none-dynamic')
        to = 0 if to.startswith('none') else secs(to)
        j = {'accept': '-j ACCEPT', 'drop': '-j DROP', 'return': '-j RETURN', 'passthrough': '', 'log': '-j LOG --log-prefix "%s "' % r.get('log-prefix', '')[:28],
             'reject': '-j REJECT', 'fasttrack-connection': '-j CONNMARK --set-xmark %s/0xffffffff' % FAST}.get(t)
        if t == 'jump':
            j = '-j ' + r['jump-target']
        elif t in ('add-dst-to-address-list', 'add-src-to-address-list'):
            j = '-j SET --add-set %s %s --exist --timeout %d' % (self.set_of(r['address-list']), t[4:7], to)
        elif j is None:
            raise Trap('input does not match any value of action')
        return ['-A %s%s -m comment --comment "%s" %s' % (c, m, r['.id'], j)]

    def rewrite(self):
        n = self.counts()
        for r in self.rules:
            r['_n'] = r.get('_n', 0) + n.get(r['.id'], 0)
        chains = {'FORWARD', 'INPUT', 'OUTPUT'}
        lines = []
        for r in self.rules:
            if r.get('disabled') in ('yes', 'true'):
                continue
            chains.add({'forward': 'FORWARD', 'input': 'INPUT', 'output': 'OUTPUT'}.get(r['chain'], r['chain']))
            if r.get('jump-target'):
                chains.add(r['jump-target'])
            lines += self.iptables(r)
        t = ['*filter'] + [':%s %s [0:0]' % (c, 'ACCEPT' if c.isupper() else '-') for c in sorted(chains)]
        # (a connection taken past the firewall)
        t.append('-A FORWARD -m connmark --mark %s -j ACCEPT' % FAST)
        t += lines + ['COMMIT', '']
        if not self.live:
            return
        r = run([self.ipt + '-restore', '-w'], '\n'.join(t))
        if r.returncode:
            raise Trap('failure: ' + r.stderr.strip()[:200])

    def rule_rows(self):
        n = self.counts()
        for r in self.rules:
            o = {k: v for k, v in r.items() if k[0] != '_'}
            o.setdefault('action', 'accept')
            o['disabled'] = 'true' if r.get('disabled') in ('yes', 'true') else 'false'
            o['invalid'] = 'false'
            o['dynamic'] = 'true' if r.get('_dyn') else 'false'
            o['packets'] = str(r.get('_n', 0) + n.get(r['.id'], 0))
            o['bytes'] = '0'
            yield o

    def rule(self, i):
        for k, r in enumerate(self.rules):
            if r['.id'] == i:
                return k
        raise Trap('no such item')

    def rule_add(self, a, dyn=False):
        before = a.pop('place-before', None)
        r = dict(a)
        self.check_rule(r)
        r['.id'] = self.id()
        if dyn:
            r['_dyn'] = True
        at = self.rule(before) if before else len(self.rules)
        self.rules.insert(at, r)
        try:
            self.rewrite()
        except Trap:
            self.rules.pop(at)
            raise
        return r['.id']

    def rule_remove(self, ids):
        for i in ids.split(','):
            self.rules.pop(self.rule(i))
        self.rewrite()

    def rule_set(self, a):
        for i in a.pop('.id').split(','):
            r = self.rules[self.rule(i)]
            n = dict(r)
            n.update(a)
            self.check_rule({k: v for k, v in n.items() if k[0] != '_'})
            r.update(a)
        self.rewrite()

    def rule_move(self, a):
        k = self.rule(a['numbers'])
        r = self.rules.pop(k)
        self.rules.insert(self.rule(a['destination']) if a.get('destination') else len(self.rules), r)
        self.rewrite()


F = {}


def ct_rows(fam):
    try:
        lines = open('/proc/net/nf_conntrack').read().splitlines()
    except OSError:
        lines = []
    for n, l in enumerate(lines):
        w = l.split()
        if w[0] != ('ipv6' if fam == 6 else 'ipv4'):
            continue
        r = {'protocol': w[2], 'timeout': show(int(w[4])), 'assured': 'true' if '[ASSURED]' in w else 'false'}
        if w[2] == 'tcp':
            r['tcp-state'] = {'SYN_SENT': 'syn-sent', 'SYN_RECV': 'syn-received', 'ESTABLISHED': 'established', 'FIN_WAIT': 'fin-wait', 'CLOSE_WAIT': 'close-wait',
                              'LAST_ACK': 'last-ack', 'TIME_WAIT': 'time-wait', 'CLOSE': 'close'}.get(w[5], w[5].lower())
        k = 0
        for x in w[5:]:
            if '=' not in x:
                continue
            a, v = x.split('=', 1)
            if fam == 6 and a in ('src', 'dst'):
                v = str(ipaddress.ip_address(v))
            if a == 'src':
                k += 1
            p = 'reply-' if k == 2 else ''
            if a in ('src', 'dst'):
                r[p + a + '-address'] = v
            elif a in ('sport', 'dport'):
                r[p + a[0].replace('s', 'src').replace('d', 'dst') + '-port'] = v
            elif a in ('packets', 'bytes'):
                r[('repl-' if k == 2 else 'orig-') + a] = v
            elif a == 'mark':
                r['fasttrack'] = 'true' if v == str(int(FAST, 16)) else 'false'
        r['.id'] = '*' + '%X' % (abs(hash((r['protocol'], r.get('src-address'), r.get('src-port'), r.get('dst-address'), r.get('dst-port')))) & 0x7fffffff)
        yield r


def ct_delete(fam, r):
    """one connection out of the kernel's list (what "conntrack -D" does)"""
    def attr(t, b, nest=False):
        n = len(b) + 4
        return struct.pack('=HH', n, t | (0x8000 if nest else 0)) + b + bytes(-n % 4)
    af = socket.AF_INET6 if fam == 6 else socket.AF_INET
    a = [socket.inet_pton(af, r[k]) for k in ('src-address', 'dst-address')]
    ip = attr(3 if fam == 6 else 1, a[0]) + attr(4 if fam == 6 else 2, a[1])
    pr = attr(1, bytes([{'tcp': 6, 'udp': 17}[r['protocol']]])) + attr(2, struct.pack('>H', int(r['src-port']))) + attr(3, struct.pack('>H', int(r['dst-port'])))
    body = struct.pack('=BBH', af, 0, 0) + attr(1, attr(1, ip, True) + attr(2, pr, True), True)
    with socket.socket(socket.AF_NETLINK, socket.SOCK_RAW, 12) as s:
        s.bind((0, 0))
        s.settimeout(3)
        s.send(struct.pack('=IHHII', 16 + len(body), 1 << 8 | 2, 5, 1, 0) + body)
        e = struct.unpack_from('=i', s.recv(4096), 16)[0]
        if e not in (0, -2):
            sys.stderr.write('connection not ended: %s %s\n' % (os.strerror(-e), r))


def neigh(fam):
    for l in run(['ip', '-%d' % fam, 'neigh', 'show']).stdout.splitlines():
        w = l.split()
        if 'lladdr' not in w:
            continue
        yield {'.id': '*1', 'address': w[0], 'mac-address': w[w.index('lladdr') + 1].upper(), 'interface': w[w.index('dev') + 1], 'complete': 'true',
               'disabled': 'false', 'invalid': 'false', 'dynamic': 'true', 'status': w[-1].lower()}


def leases():
    try:
        for l in open(W + '/leases'):
            m, a, n = (l.split() + ['', ''])[:3]
            yield {'.id': '*2', 'address': a, 'mac-address': m.upper(), 'active-address': a, 'active-mac-address': m.upper(), 'host-name': n, 'dynamic': 'true',
                   'disabled': 'false', 'status': 'bound'}
    except OSError:
        pass


def routes(fam):
    for l in run(['ip', '-%d' % fam, 'route', 'show']).stdout.splitlines():
        w = l.split()
        if w[0] == 'default':
            gw, dev = w[w.index('via') + 1], w[w.index('dev') + 1]
            yield {'.id': '*3', 'dst-address': '::/0' if fam == 6 else '0.0.0.0/0', 'gateway': gw, 'immediate-gw': '%s%%%s' % (gw, dev), 'active': 'true'}
        elif '/' in w[0] and 'dev' in w:
            yield {'.id': '*4', 'dst-address': w[0], 'gateway': w[w.index('dev') + 1], 'immediate-gw': w[w.index('dev') + 1], 'active': 'true'}


def query(rows, qs):
    for r in rows:
        st = []
        for q in qs:
            q = q[1:]
            if q[0] == '#':
                for o in q[1:]:
                    if o == '!':
                        st.append(not st.pop())
                    elif o in '&|':
                        b, a = st.pop(), st.pop()
                        st.append((a and b) if o == '&' else (a or b))
            elif q[0] == '-':
                st.append(q[1:] not in r)
            elif '=' in q:
                k, v = q.lstrip('=').split('=', 1)
                st.append(r.get(k) == v)
            else:
                st.append(q in r)
        if all(st):
            yield r


def note(f, s):
    with open(W + '/' + f, 'a') as o:
        o.write(s + '\n')


def table(path):
    m = re.fullmatch(r'/(ip|ipv6)/firewall/(filter|address-list|connection)', path)
    if m:
        fam = 6 if m.group(1) == 'ipv6' else 4
        if fam == 6 and not V6:
            return iter(())
        return {'filter': lambda: F[fam].rule_rows(), 'address-list': lambda: F[fam].list_rows(), 'connection': lambda: ct_rows(fam)}[m.group(2)]()
    if path == '/ip/arp':
        return neigh(4)
    if path == '/ipv6/neighbor':
        return neigh(6) if V6 else iter(())
    if path == '/ip/dhcp-server/lease':
        return leases()
    if path in ('/ip/route', '/ipv6/route'):
        return routes(6 if path[3] == 'v' else 4)
    if path == '/interface/bridge':
        return iter([{'.id': '*7', 'name': 'bridge'}])
    if path == '/system/resource':
        return iter([{'version': '7.23.7 (long-term)', 'board-name': 'stand-in', 'architecture-name': 'x86_64', 'uptime': '1h', 'cpu-load': '3', 'free-memory': '600000000', 'total-memory': '1000000000', 'free-hdd-space': '90000000', 'total-hdd-space': '128000000'}])
    if path == '/system/clock':
        # (folder/offset: another one than New York's - a router that has just started doesn't know its zone yet)
        o = open(W + '/offset').read().strip() if os.path.exists(W + '/offset') else '-05:00'
        return iter([{'gmt-offset': o, 'time-zone-name': 'America/New_York', 'dst-active': 'false'}])
    if path == '/ip/dns':
        # (folder/dns: lines name=value instead of these)
        d = {'servers': '', 'dynamic-servers': '10.99.0.2', 'use-doh-server': '', 'allow-remote-requests': 'true'}
        d.update(l.rstrip('\n').split('=', 1) for l in (open(W + '/dns') if os.path.exists(W + '/dns') else ()))
        return iter([{k: v for k, v in d.items() if not k.startswith('container')}])
    if path == '/container':
        # ("dns" is only there when somebody has set it)
        r = [{'.id': '*2', 'name': 'other', 'dns': '9.9.9.9'}, {'.id': '*1', 'name': 'lobbyfence', 'default-dns': '10.99.0.2'}]
        if os.path.exists(W + '/container-dns'):
            r[1]['dns'] = open(W + '/container-dns').read().strip()
        r[1]['comment'] = COMMENT[0]
        return iter(r)
    if path == '/log':
        # (with one line as RouterOS writes them about the command that made the container)
        rows = [{'time': '2026-12-28 12:00:00', 'topics': 'system,info', 'message': 'container changed by admin (/container set lobbyfence comment=http://172.31.77.2/#t=secrettoken)'}]
        for l in open(W + '/log') if os.path.exists(W + '/log') else ():
            lvl, _, m = l.rstrip('\n').partition(': ')
            rows.append({'time': '2026-12-28 12:00:01', 'topics': 'script,' + lvl, 'message': m})
        return iter(rows)
    if path == '/ipv6/settings':
        return iter([{'disable-ipv6': 'false' if V6 else 'true', 'forward': 'true'}])
    if path == '/system/package':
        return iter([{'.id': '*1', 'name': 'routeros', 'version': '7.23.7'}])
    raise Trap('no such command prefix')


def command(cmd, a, qs, send):
    """one command: rows go out through send(); returns what !done brings"""
    path, _, verb = cmd.rpartition('/')
    if path == '/log' and verb in ('info', 'warning', 'error', 'debug'):
        note('log', '%s: %s' % (verb, a.get('message', '')))
        return {}
    if verb == 'print':
        props = a.get('.proplist')
        props = props.split(',') if props else None
        n = 0
        for r in list(query(table(path), qs)):
            n += 1
            if 'count-only' not in a:
                send(['!re'] + ['=%s=%s' % (k, v) for k, v in r.items() if (props is None and k != '.id') or props is None or k in props])
        return {'ret': str(n)} if 'count-only' in a else {}
    if path == '/container' and verb == 'set' and a.get('.id') == '*1' and 'comment' in a:
        COMMENT[0] = a['comment']
        note('calls', cmd + ' comment')
        return {}
    m = re.fullmatch(r'/(ip|ipv6)/firewall/(filter|address-list|connection)', path)
    if not m:
        raise Trap('no such command prefix' if not path else 'no such command')
    fam = 6 if m.group(1) == 'ipv6' else 4
    f = F[fam]
    note('calls', cmd + ' ' + ' '.join('%s=%s' % x for x in a.items()))
    what = m.group(2)
    if what == 'filter':
        if verb == 'add':
            return {'ret': f.rule_add(a)}
        if verb == 'remove':
            f.rule_remove(a.get('.id') or a['numbers'])
            return {}
        if verb == 'set':
            f.rule_set(a)
            return {}
        if verb == 'move':
            f.rule_move(a)
            return {}
    if what == 'address-list':
        if verb == 'add':
            return {'ret': f.list_add(a)}
        if verb == 'remove':
            f.list_remove(a.get('.id') or a['numbers'])
            return {}
        if verb == 'set':
            f.list_set(a)
            return {}
    if what == 'connection' and verb == 'remove':
        ids = set((a.get('.id') or a['numbers']).split(','))
        hit = [r for r in ct_rows(fam) if r['.id'] in ids]
        for r in hit:
            ct_delete(fam, r)
        if not hit:
            raise Trap('no such item')
        return {}
    raise Trap('no such command')


class Conn(threading.Thread):
    def __init__(self, s, who):
        super().__init__(daemon=True)
        self.s, self.who, self.f = s, who, s.makefile('rb')

    def word(self):
        c = self.f.read(1)
        if not c:
            raise EOFError
        n = c[0]
        if n >= 0xF0:
            n, more = 0, 4
        elif n >= 0xE0:
            n, more = n & 0x0F, 3
        elif n >= 0xC0:
            n, more = n & 0x1F, 2
        elif n >= 0x80:
            n, more = n & 0x3F, 1
        else:
            more = 0
        for b in self.f.read(more):
            n = n << 8 | b
        return self.f.read(n).decode('utf-8', 'replace')

    def sentence(self):
        o = []
        while True:
            w = self.word()
            if not w:
                if o:
                    return o
                continue
            o.append(w)

    def send(self, words):
        b = b''
        for w in words:
            w = w.encode()
            n = len(w)
            b += (bytes([n]) if n < 0x80 else (n | 0x8000).to_bytes(2, 'big') if n < 0x4000 else (n | 0xC00000).to_bytes(3, 'big') if n < 0x200000 else (n | 0xE0000000).to_bytes(4, 'big')) + w
        self.s.sendall(b + b'\0')

    def run(self):
        ok = False
        try:
            while True:
                w = self.sentence()
                a = {}
                qs = []
                tag = []
                for x in w[1:]:
                    if x[0] == '=':
                        k, _, v = x[1:].partition('=')
                        a[k] = v
                    elif x[0] == '?':
                        qs.append(x)
                    elif x.startswith('.tag='):
                        tag = [x]
                try:
                    if w[0] == '/login':
                        pw = open(W + '/password').read().strip()
                        ok = a.get('name') == 'lobbyfence' and a.get('password') == pw
                        note('logins', '%s %s' % ('ok' if ok else 'REFUSED', self.who[0]))
                        if not ok:
                            raise Trap('invalid user name or password (6)')
                        r = {}
                    elif not ok:
                        self.send(['!fatal', 'not logged in'])
                        self.s.close()
                        return
                    elif w[0] == '/quit':
                        self.send(['!fatal', 'session terminated on request'])
                        self.s.close()
                        return
                    else:
                        with LOCK:
                            r = command(w[0], a, qs, lambda x: self.send(x + tag))
                    self.send(['!done'] + tag + ['=%s=%s' % x for x in r.items()])
                except Trap as e:
                    self.send(['!trap'] + tag + ['=message=%s' % e])
                    self.send(['!done'] + tag)
                except (EOFError, OSError):
                    raise
                except Exception as e:
                    sys.stderr.write('%r: %r\n' % (w, e))
                    self.send(['!trap'] + tag + ['=message=internal error'])
                    self.send(['!done'] + tag)
        except (EOFError, OSError):
            pass


def seed():
    for fam in F:
        # (RouterOS's own first one: a counter that can't be moved or taken out)
        F[fam].rule_add({'chain': 'forward', 'action': 'passthrough', 'comment': 'special dummy rule to show fasttrack counters'}, dyn=True)
    try:
        lines = open(W + '/seed').read().splitlines()
    except OSError:
        return
    for l in lines:
        fam = 4
        if l.startswith('6 '):
            fam, l = 6, l[2:]
        if l.strip() and fam in F:
            F[fam].rule_add(dict(x.split('=', 1) for x in l.split('\t')))


def main():
    global W, LAG, V6, IPSET
    addr, port, W = sys.argv[1:4]
    LAG = '--lag' in sys.argv
    V6 = '--no-v6' not in sys.argv
    IPSET = Ipset()
    F[4] = Family(4)
    if V6:
        F[6] = Family(6)
    seed()
    s = socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind((addr, int(port)))
    s.listen(16)
    note('log', 'ready')
    # (the lists as the kernel has them: what a rule added is first seen when it was, not when somebody asks)
    if LAG:
        def look():
            while True:
                time.sleep(.3)
                with LOCK:
                    for f in F.values():
                        f.sync()
        threading.Thread(target=look, daemon=True).start()
    while True:
        c, who = s.accept()
        c.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        Conn(c, who).start()


if __name__ == '__main__':
    main()
