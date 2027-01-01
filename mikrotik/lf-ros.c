/*
 * lf-ros - LobbyFence's link to RouterOS (MikroTik)
 *
 * On a MikroTik LobbyFence runs in a container. Its rules and lists are the
 * router's own (IP > Firewall), set up through RouterOS's API (port 8728). Every
 * sign-in there puts a line into the router's log, so there is only one: this
 * program stays signed in ("serve") and the scripts ask it, over a socket in
 * LobbyFence's RAM folder ("lf-ros <command> ...", which starts it when needed).
 *
 *   get PATH PROP,PROP... [?QUERY...]   a table, one line an entry (tabs in between)
 *   do PATH [=NAME=VALUE...]            any other command; prints what it returns
 *   lists < file                        lists with exactly these addresses:
 *                                         "= <4|6> <list>", then one address a line
 *   members <4|6>:<list>...             "<address> <seconds left, -1: for good> <list>"
 *   clear <4|6>:<list>...               empties lists
 *   rules <4|6> < file                  LobbyFence's rules, in this order: a line each,
 *                                         "name=value<tab>name=value..."; the first one is
 *                                         the way into them (chain=forward). "@" in chain
 *                                         names: the set of chains (a or b) - new ones are
 *                                         made next to the old ones and switched to in one step.
 *                                         Prints "<same|new> <checksum> <rules>"
 *   check <4|6> <checksum> <rules>      are they all there, and first? (exit code; says what is not)
 *   counters <4|6>...                   "<comment><tab><packets>" of LobbyFence's rules
 *   on <seconds> <4|6>...               the rules work for that long (list lf-on)
 *   off                                 ... no longer, from now on
 *   ct <4|6> [address...]               the connection list (these devices'), like /proc/net/nf_conntrack
 *   kick <address>...                   ends the connections with these servers
 *   net <folder>                        the router's neighbours, leases and default routes, as files
 *   log <level> <text>                  a line in the router's log
 *   remove [<4|6>:<list>...|all]        LobbyFence's rules and lists out of the router
 *   stop                                ends the lasting connection
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#define IDLE_MS 20000          /* longest silence while waiting for an answer */
#define WINDOW 64              /* commands sent before their answers are read */
#define IN_MAX (32 << 20)

/* ------------------------------------------------------------- helpers */

typedef struct { char *p; size_t n, cap; } buf;

static void *xrealloc(void *p, size_t n) {
	p = realloc(p, n ? n : 1);
	if (!p) { fputs("lf-ros: out of memory\n", stderr); exit(1); }
	return p;
}
static char *xstrdup(const char *s) { size_t n = strlen(s) + 1; return memcpy(xrealloc(NULL, n), s, n); }
static void b_add(buf *b, const void *d, size_t n) {
	if (b->n + n + 1 > b->cap) { b->cap = (b->n + n + 1) * 2; b->p = xrealloc(b->p, b->cap); }
	if (n) memcpy(b->p + b->n, d, n);
	b->n += n; b->p[b->n] = 0;
}
static void b_str(buf *b, const char *s) { b_add(b, s, strlen(s)); }
static void b_fmt(buf *b, const char *f, ...) {
	char t[1024]; va_list a; int n;
	va_start(a, f); n = vsnprintf(t, sizeof t, f, a); va_end(a);
	if (n > 0) b_add(b, t, (size_t)n < sizeof t ? (size_t)n : sizeof t - 1);
}
static void b_free(buf *b) { free(b->p); memset(b, 0, sizeof *b); }

/* a value on a line of its own table: no tabs, no line ends */
static void b_cell(buf *b, const char *s) {
	size_t at = b->n;
	b_str(b, s);
	for (; at < b->n; at++) if ((unsigned char)b->p[at] < 32) b->p[at] = ' ';
}

static buf out, err;           /* what the command that runs right now says */
static int failed;             /* its exit code */
static void fail(const char *f, ...) {
	char t[700]; va_list a;
	va_start(a, f); vsnprintf(t, sizeof t, f, a); va_end(a);
	b_fmt(&err, "%s\n", t); failed = 1;
}

static const char *env(const char *n, const char *d) { const char *v = getenv(n); return v && *v ? v : d; }

/* RouterOS writes times as 23h59m27s, 1w2d, 00:00:27 or 3d00:01:02 (and 500ms) -> seconds */
static long secs(const char *s) {
	long t = 0, v = 0; int any = 0, colons = 0; const char *p;
	for (p = s; *p; p++) colons += *p == ':';
	for (p = s; *p; p++) {
		if (isdigit((unsigned char)*p)) { v = v * 10 + (*p - '0'); any = 1; continue; }
		if (*p == 'm' && p[1] == 's') { v = 0; break; }
		switch (*p) {
			case 'w': t += v * 604800; break;
			case 'd': t += v * 86400; break;
			case 'h': t += v * 3600; break;
			case 'm': t += v * 60; break;
			case 's': t += v; break;
			case ':': t += v * (colons == 2 ? 3600 : 60); colons--; break;
			case '.': return t + v;
			default: return any ? t : -1;
		}
		v = 0;
	}
	return any ? t + v : -1;
}

/* an address as RouterOS shows it: "1.2.3.4", "10.0.0.0/8", "2001:db8::/32" - a
   single one without its length. 0 when it is none of that family */
static int norm(int fam, const char *in, char *o, size_t on) {
	char t[64], *s; unsigned char a[16]; int max = fam == 6 ? 128 : 32, len = max, i, af = fam == 6 ? AF_INET6 : AF_INET;
	if (strlen(in) >= sizeof t) return 0;
	strcpy(t, in);
	if ((s = strchr(t, '/'))) {
		char *e; *s++ = 0; len = (int)strtol(s, &e, 10);
		if (e == s || *e || len < 0 || len > max) return 0;
	}
	if (inet_pton(af, t, a) != 1) return 0;
	for (i = 0; i < max / 8; i++) if (len < (i + 1) * 8) a[i] &= len <= i * 8 ? 0 : (unsigned char)(0xff << (8 - len % 8));
	if (!inet_ntop(af, a, t, sizeof t)) return 0;
	if (len < max) snprintf(o, on, "%s/%d", t, len); else snprintf(o, on, "%s", t);
	return 1;
}

/* --------------------------------------------------- RouterOS's API */

static int afd = -1;
static char *user, *pass, aerr[400], self_ip[64];
static unsigned char rbuf[65536];
static size_t rpos, rlen;
static buf wbuf;

static void a_close(void) { if (afd >= 0) close(afd); afd = -1; rpos = rlen = 0; wbuf.n = 0; }

static int a_byte(void) {
	if (rpos == rlen) {
		struct pollfd p = { afd, POLLIN, 0 }; ssize_t n; int r;
		do r = poll(&p, 1, IDLE_MS); while (r < 0 && errno == EINTR);
		if (r <= 0) { snprintf(aerr, sizeof aerr, "RouterOS did not answer"); return -1; }
		do n = read(afd, rbuf, sizeof rbuf); while (n < 0 && errno == EINTR);
		if (n <= 0) { snprintf(aerr, sizeof aerr, "RouterOS closed the connection"); return -1; }
		rpos = 0; rlen = (size_t)n;
	}
	return rbuf[rpos++];
}

/* one answer: its words, one after the other */
typedef struct { buf b; size_t at[200]; int n; } sent;

static int a_read(sent *s) {
	s->n = 0; s->b.n = 0;
	for (;;) {
		int c = a_byte(), more; size_t len, i;
		if (c < 0) return 0;
		if (c < 0x80) { len = (size_t)c; more = 0; }
		else if (c < 0xC0) { len = c & 0x3F; more = 1; }
		else if (c < 0xE0) { len = c & 0x1F; more = 2; }
		else if (c < 0xF0) { len = c & 0x0F; more = 3; }
		else { len = 0; more = 4; }
		while (more--) { if ((c = a_byte()) < 0) return 0; len = len << 8 | (size_t)c; }
		if (!len) { if (s->n) return 1; continue; }
		if (len > (16 << 20)) { snprintf(aerr, sizeof aerr, "an answer RouterOS never gives"); return 0; }
		if (s->n < 200) s->at[s->n++] = s->b.n;
		for (i = 0; i < len; ) {
			size_t k;
			if (rpos == rlen) { if ((c = a_byte()) < 0) return 0; rpos--; }
			k = rlen - rpos < len - i ? rlen - rpos : len - i;
			b_add(&s->b, rbuf + rpos, k); rpos += k; i += k;
		}
		b_add(&s->b, "", 1);
	}
}
static const char *s_word(const sent *s, int i) { return i < s->n ? s->b.p + s->at[i] : ""; }
/* the value of "=name=...", or NULL */
static const char *s_get(const sent *s, const char *name) {
	size_t k = strlen(name); int i;
	for (i = 1; i < s->n; i++) {
		const char *w = s_word(s, i);
		if (*w == '=' && !strncmp(w + 1, name, k) && w[k + 1] == '=') return w + k + 2;
	}
	return NULL;
}
static const char *s_val(const sent *s, const char *name) { const char *v = s_get(s, name); return v ? v : ""; }
static int s_is(const sent *s, const char *name, int yes) {
	const char *v = s_val(s, name); int y = !strcmp(v, "true") || !strcmp(v, "yes");
	return y == yes;
}

static void w_word(const char *s) {
	size_t n = strlen(s); unsigned char h[5]; int k;
	if (n < 0x80) { h[0] = (unsigned char)n; k = 1; }
	else if (n < 0x4000) { h[0] = (unsigned char)(n >> 8 | 0x80); h[1] = (unsigned char)n; k = 2; }
	else if (n < 0x200000) { h[0] = (unsigned char)(n >> 16 | 0xC0); h[1] = (unsigned char)(n >> 8); h[2] = (unsigned char)n; k = 3; }
	else { h[0] = (unsigned char)(n >> 24 | 0xE0); h[1] = (unsigned char)(n >> 16); h[2] = (unsigned char)(n >> 8); h[3] = (unsigned char)n; k = 4; }
	b_add(&wbuf, h, (size_t)k); b_add(&wbuf, s, n);
}
static void w_fmt(const char *f, ...) {
	char t[600]; va_list a;
	va_start(a, f); vsnprintf(t, sizeof t, f, a); va_end(a);
	w_word(t);
}
static void w_end(void) { b_add(&wbuf, "", 1); }
static int w_flush(void) {
	size_t i = 0;
	while (i < wbuf.n) {
		ssize_t n = send(afd, wbuf.p + i, wbuf.n - i, MSG_NOSIGNAL);
		if (n < 0 && errno == EINTR) continue;
		if (n <= 0) { snprintf(aerr, sizeof aerr, "the connection to RouterOS broke: %s", strerror(errno)); wbuf.n = 0; return 0; }
		i += (size_t)n;
	}
	wbuf.n = 0;
	return 1;
}

typedef void (*row_fn)(const sent *, void *);

/* answers up to !done: 1, or -1 when RouterOS refused it (aerr says why), 0 when the connection is gone */
static int a_answer(row_fn row, void *arg, buf *ret) {
	static sent s; int bad = 0;
	for (;;) {
		const char *w;
		if (!a_read(&s)) { a_close(); return 0; }
		w = s_word(&s, 0);
		if (!strcmp(w, "!re")) { if (row) row(&s, arg); }
		else if (!strcmp(w, "!trap")) { if (!bad) snprintf(aerr, sizeof aerr, "%s", s_val(&s, "message")); bad = 1; }
		else if (!strcmp(w, "!fatal")) { snprintf(aerr, sizeof aerr, "RouterOS: %s", s_word(&s, 1)); a_close(); return 0; }
		else if (!strcmp(w, "!done")) { if (ret && s_get(&s, "ret")) b_str(ret, s_get(&s, "ret")); return bad ? -1 : 1; }
	}
}

/* the container's way out: its gateway is the router */
static int gateway(char *o, size_t n) {
	char l[256], dev[64]; unsigned long d, g, m; FILE *f = fopen("/proc/net/route", "r"); struct in_addr a; int ok = 0;
	if (!f) return 0;
	while (!ok && fgets(l, sizeof l, f))
		if (sscanf(l, "%63s %lx %lx %*s %*s %*s %*s %lx", dev, &d, &g, &m) == 4 && !d && !m && g) {
			a.s_addr = (in_addr_t)g; snprintf(o, n, "%s", inet_ntoa(a)); ok = 1;
		}
	fclose(f);
	return ok;
}

static int a_connect(void) {
	struct addrinfo h = { 0 }, *l, *a; char gw[64]; const char *host = env("LF_ROS_HOST", ""); int one = 1, e, r;
	struct sockaddr_storage me; socklen_t ml = sizeof me;
	if (!*host) { if (!gateway(gw, sizeof gw)) { snprintf(aerr, sizeof aerr, "the container has no gateway"); return 0; } host = gw; }
	h.ai_socktype = SOCK_STREAM;
	if ((e = getaddrinfo(host, env("LF_ROS_PORT", "8728"), &h, &l))) { snprintf(aerr, sizeof aerr, "%s: %s", host, gai_strerror(e)); return 0; }
	for (a = l; a && afd < 0; a = a->ai_next) {
		struct pollfd p; socklen_t el = sizeof e;
		if ((afd = socket(a->ai_family, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0)) < 0) continue;
		if (connect(afd, a->ai_addr, a->ai_addrlen) && errno != EINPROGRESS) { e = errno; close(afd); afd = -1; continue; }
		p.fd = afd; p.events = POLLOUT;
		if (poll(&p, 1, 5000) <= 0) e = ETIMEDOUT;
		else getsockopt(afd, SOL_SOCKET, SO_ERROR, &e, &el);
		if (e) { close(afd); afd = -1; }
	}
	freeaddrinfo(l);
	if (afd < 0) { snprintf(aerr, sizeof aerr, "RouterOS's API (port %s) can't be reached: %s", env("LF_ROS_PORT", "8728"), strerror(e)); return 0; }
	fcntl(afd, F_SETFL, fcntl(afd, F_GETFL) & ~O_NONBLOCK);
	setsockopt(afd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
	setsockopt(afd, SOL_SOCKET, SO_KEEPALIVE, &one, sizeof one);
	if (!getsockname(afd, (struct sockaddr *)&me, &ml) && me.ss_family == AF_INET)
		inet_ntop(AF_INET, &((struct sockaddr_in *)&me)->sin_addr, self_ip, sizeof self_ip);
	w_word("/login"); w_fmt("=name=%s", user); w_fmt("=password=%s", pass); w_end();
	r = w_flush() ? a_answer(NULL, NULL, NULL) : 0;
	if (r == 1) return 1;
	if (r < 0) { char t[sizeof aerr]; strcpy(t, aerr); snprintf(aerr, sizeof aerr, "RouterOS did not accept LobbyFence's sign-in: %.250s", t); }
	a_close();
	return 0;
}

/* signed in? (a connection that went away meanwhile - the API was switched off and
   on, the router's settings were reset - shows as readable while nothing was asked) */
static int a_ready(void) {
	struct pollfd p = { afd, POLLIN, 0 };
	if (afd >= 0 && (rpos != rlen || poll(&p, 1, 0) != 0)) a_close();
	return afd >= 0 || a_connect();
}

/* one command and its answer: the words come from the caller between a_ready and this */
static int a_go(row_fn row, void *arg, buf *ret) {
	w_end();
	return w_flush() ? a_answer(row, arg, ret) : (a_close(), 0);
}

static const char *FW(int fam) { return fam == 6 ? "/ipv6/firewall" : "/ip/firewall"; }

/* many small commands: sent ahead, WINDOW at a time (their order does not matter) */
static int p_open, p_bad;
static char p_err[300];
static int p_take(int upto) { /* reads answers until only that many are open */
	static sent s;
	while (p_open > upto) {
		const char *w;
		if (!a_read(&s)) { a_close(); p_open = 0; return 0; }
		w = s_word(&s, 0);
		if (!strcmp(w, "!trap")) {
			/* (there already, or gone already: as wanted) */
			const char *m = s_val(&s, "message");
			if (!strstr(m, "already have such entry") && !strstr(m, "no such item")) { if (!p_bad++) snprintf(p_err, sizeof p_err, "%s", m); }
		} else if (!strcmp(w, "!fatal")) { snprintf(aerr, sizeof aerr, "RouterOS: %s", s_word(&s, 1)); a_close(); p_open = 0; return 0; }
		else if (!strcmp(w, "!done")) p_open--;
	}
	return 1;
}
static int p_sent(void) { /* a command was written: count it, and send what has gathered */
	static int n;
	w_fmt(".tag=%d", ++n & 0xffff); w_end();
	if (++p_open < WINDOW) return 1;
	return w_flush() ? p_take(WINDOW / 2) : (a_close(), p_open = 0, 0);
}
static int p_all(void) { return w_flush() ? p_take(0) : (a_close(), p_open = 0, 0); }

/* ------------------------------------------------------------- lists */

typedef struct { char *addr, *id; long left; } entry;
typedef struct { int fam; char name[64]; entry *e; size_t n, cap; } list;

static void l_add(list *l, const char *addr, const char *id, long left) {
	if (l->n == l->cap) { l->cap = l->cap ? l->cap * 2 : 64; l->e = xrealloc(l->e, l->cap * sizeof *l->e); }
	l->e[l->n].addr = xstrdup(addr); l->e[l->n].id = id ? xstrdup(id) : NULL; l->e[l->n++].left = left;
}
static void l_free(list *l, size_t n) {
	size_t i, k;
	for (i = 0; i < n; i++) { for (k = 0; k < l[i].n; k++) { free(l[i].e[k].addr); free(l[i].e[k].id); } free(l[i].e); }
	free(l);
}
static int by_addr(const void *a, const void *b) { return strcmp(((const entry *)a)->addr, ((const entry *)b)->addr); }

typedef struct { list *l; size_t n; int fam; } lread;
static void l_row(const sent *s, void *arg) {
	lread *r = arg; const char *name = s_val(s, "list"), *a = s_val(s, "address"), *t = s_get(s, "timeout"); char o[64]; size_t i;
	if (s_is(s, "disabled", 1)) return;
	for (i = 0; i < r->n; i++) if (r->l[i].fam == r->fam && !strcmp(r->l[i].name, name)) {
		l_add(&r->l[i], norm(r->fam, a, o, sizeof o) ? o : a, s_val(s, ".id"), t ? secs(t) : -1);
		return;
	}
}
/* what is in these lists right now (their entries are added to l[].e) */
static int l_fetch(list *l, size_t n) {
	int fam; size_t i, k;
	for (fam = 4; fam <= 6; fam += 2)
		for (i = 0; i < n; ) {
			lread r = { l, n, fam }; int q = 0, x, ok;
			for (k = i; k < n && q < 24; k++) if (l[k].fam == fam) q++;
			if (!q) break;
			if (!a_ready()) return 0;
			w_fmt("%s/address-list/print", FW(fam)); w_word("=.proplist=.id,list,address,timeout,disabled");
			for (q = 0; i < k; i++) if (l[i].fam == fam) { w_fmt("?list=%s", l[i].name); q++; }
			for (x = 1; x < q; x++) w_word("?#|");
			if ((ok = a_go(l_row, &r, NULL)) != 1) return ok < 0 ? -1 : 0;
		}
	return 1;
}
/* "4:lf-z1-in" */
static int l_arg(const char *a, list *l) {
	memset(l, 0, sizeof *l);
	if ((a[0] != '4' && a[0] != '6') || a[1] != ':' || !a[2] || strlen(a + 2) >= sizeof l->name) { fail("not a list: %s", a); return 0; }
	l->fam = a[0] - '0'; strcpy(l->name, a + 2);
	return 1;
}

static int no_dynamic;    /* an older RouterOS: "dynamic" is not known, a long time does the same */
static int l_put(int fam, const char *name, const char *addr) {
	w_fmt("%s/address-list/add", FW(fam)); w_fmt("=list=%s", name); w_fmt("=address=%s", addr);
	w_word(no_dynamic ? "=timeout=5w" : "=dynamic=yes");
	return p_sent();
}
static int l_drop(int fam, entry **e, size_t n) {
	size_t i, k; buf b = { 0 }; int ok = 1;
	for (i = 0; ok && i < n; i = k) {
		b.n = 0; b_str(&b, "=.id=");
		for (k = i; k < n && k < i + 50; k++) { if (k > i) b_str(&b, ","); b_str(&b, e[k]->id); }
		w_fmt("%s/address-list/remove", FW(fam)); w_word(b.p);
		ok = p_sent();
	}
	b_free(&b);
	return ok;
}

static void c_lists(char *in) {
	list *want = NULL, *have; size_t n = 0, i, a, b; char *s, *nl, o[64]; long added = 0, gone = 0; int r;
	for (s = in; s && *s; s = nl) {
		if ((nl = strchr(s, '\n'))) *nl++ = 0;
		if (*s == '=') {
			char nm[64]; int fam;
			if (sscanf(s, "= %d %63s", &fam, nm) != 2 || (fam != 4 && fam != 6)) { fail("not a list: %s", s); goto end; }
			want = xrealloc(want, (n + 1) * sizeof *want); memset(&want[n], 0, sizeof *want);
			want[n].fam = fam; strcpy(want[n++].name, nm);
		} else if (*s && n) {
			if (norm(want[n - 1].fam, s, o, sizeof o)) l_add(&want[n - 1], o, NULL, 0);
			else b_fmt(&err, "%s: not an address: %s\n", want[n - 1].name, s);
		}
	}
	have = xrealloc(NULL, (n + 1) * sizeof *have);
	for (i = 0; i < n; i++) { have[i] = want[i]; have[i].e = NULL; have[i].n = have[i].cap = 0; }
	if ((r = l_fetch(have, n)) != 1) { fail("%s", aerr); l_free(have, n); goto end; }
	p_bad = 0; p_open = 0;
again:
	for (i = 0; i < n; i++) {
		entry **away = xrealloc(NULL, (have[i].n + 1) * sizeof *away); size_t w = 0; int ok = 1;
		qsort(want[i].e, want[i].n, sizeof(entry), by_addr); qsort(have[i].e, have[i].n, sizeof(entry), by_addr);
		/* the new ones first, so nobody is without them for a moment */
		for (a = b = 0; ok && (a < want[i].n || b < have[i].n); ) {
			int c = a == want[i].n ? 1 : b == have[i].n ? -1 : strcmp(want[i].e[a].addr, have[i].e[b].addr);
			if (!c) { char *x = want[i].e[a].addr; while (a < want[i].n && !strcmp(want[i].e[a].addr, x)) a++; b++; while (b < have[i].n && !strcmp(have[i].e[b].addr, x)) away[w++] = &have[i].e[b++]; }
			else if (c < 0) { char *x = want[i].e[a].addr; ok = l_put(want[i].fam, want[i].name, x); added++; while (a < want[i].n && !strcmp(want[i].e[a].addr, x)) a++; }
			else away[w++] = &have[i].e[b++];
		}
		ok = ok && l_drop(want[i].fam, away, w); gone += (long)w;
		free(away);
		if (!ok) { fail("%s", aerr); l_free(have, n); goto end; }
	}
	if (!p_all()) { fail("%s", aerr); l_free(have, n); goto end; }
	if (p_bad && !no_dynamic && strstr(p_err, "dynamic")) {
		no_dynamic = 1; p_bad = 0; added = 0;
		for (i = 0; i < n; i++) { size_t k; for (k = 0; k < have[i].n; k++) { free(have[i].e[k].addr); free(have[i].e[k].id); } free(have[i].e); have[i].e = NULL; have[i].n = have[i].cap = 0; }
		if (l_fetch(have, n) == 1) goto again;
	}
	l_free(have, n);
	if (p_bad) fail("RouterOS refused %d address(es): %s", p_bad, p_err);
	b_fmt(&out, "%ld %ld\n", added, gone);
end:
	l_free(want, n);
}

static void c_members(int c, char **v) {
	list *l = xrealloc(NULL, (size_t)(c + 1) * sizeof *l); int i; size_t k; int n = 0;
	for (i = 0; i < c; i++) if (l_arg(v[i], &l[n])) n++;
	if (!failed && n && l_fetch(l, (size_t)n) != 1) fail("%s", aerr);
	for (i = 0; !failed && i < n; i++) for (k = 0; k < l[i].n; k++) b_fmt(&out, "%s %ld %s\n", l[i].e[k].addr, l[i].e[k].left, l[i].name);
	l_free(l, (size_t)n);
}

static void c_clear(int c, char **v) {
	list *l = xrealloc(NULL, (size_t)(c + 1) * sizeof *l); int i, n = 0; size_t k;
	for (i = 0; i < c; i++) if (l_arg(v[i], &l[n])) n++;
	p_bad = p_open = 0;
	if (!failed && n && l_fetch(l, (size_t)n) != 1) fail("%s", aerr);
	for (i = 0; !failed && i < n; i++) {
		entry **e = xrealloc(NULL, (l[i].n + 1) * sizeof *e);
		for (k = 0; k < l[i].n; k++) e[k] = &l[i].e[k];
		if (!l_drop(l[i].fam, e, l[i].n)) fail("%s", aerr);
		free(e);
	}
	if (!failed && !p_all()) fail("%s", aerr);
	l_free(l, (size_t)n);
}

/* ------------------------------------------------------------- rules */

/* LobbyFence's chains: "lfa-..." and "lfb-..." */
static int ours(const char *chain) { return chain[0] == 'l' && chain[1] == 'f' && (chain[2] == 'a' || chain[2] == 'b') && chain[3] == '-' ? chain[2] : 0; }

typedef struct {
	char *hook, *hookc, *first;   /* the way in: its id and comment; the first rule of forward one can put it before */
	int hookset, hookoff, late;   /* the chains it leads to; switched off; behind a rule that takes connections past the firewall */
	long n[2];                    /* rules in each set of chains */
	buf ids[2], extra;            /* their ids; more ways in than one */
	int past;                     /* (while reading: such a rule was seen) */
} fwnow;

static void r_row(const sent *s, void *arg) {
	fwnow *f = arg; const char *ch = s_val(s, "chain"), *ac = s_val(s, "action"), *id = s_val(s, ".id"); int g;
	if ((g = ours(ch))) {
		buf *b = &f->ids[g - 'a'];
		if (b->n) b_str(b, ",");
		b_str(b, id);
		if (!s_is(s, "disabled", 1)) f->n[g - 'a']++;
		return;
	}
	if (strcmp(ch, "forward")) return;
	if (!strcmp(ac, "jump") && (g = ours(s_val(s, "jump-target")))) {
		if (f->hook) { if (f->extra.n) b_str(&f->extra, ","); b_str(&f->extra, id); return; }
		f->hook = xstrdup(id); f->hookc = xstrdup(s_val(s, "comment")); f->hookset = g; f->hookoff = s_is(s, "disabled", 1);
		f->late = f->past;
		return;
	}
	if (s_is(s, "dynamic", 1)) return;
	if (!f->first) f->first = xstrdup(id);
	/* (an established connection that is accepted before LobbyFence sees it, or taken past the firewall) */
	if (!s_is(s, "disabled", 1) && !strcmp(ac, "fasttrack-connection")) f->past = 1;
	if (!s_is(s, "disabled", 1) && !strcmp(ac, "accept") && strstr(s_val(s, "connection-state"), "established")) f->past = 1;
}
static int r_fetch(int fam, fwnow *f) {
	int r;
	memset(f, 0, sizeof *f);
	if (!a_ready()) return 0;
	w_fmt("%s/filter/print", FW(fam)); w_word("=.proplist=.id,chain,action,jump-target,comment,dynamic,disabled,connection-state");
	r = a_go(r_row, f, NULL);
	return r;
}
static void r_free(fwnow *f) { free(f->hook); free(f->hookc); free(f->first); b_free(&f->ids[0]); b_free(&f->ids[1]); b_free(&f->extra); }

/* rules away: "*1,*2,..." in pieces */
static int r_drop(int fam, const char *ids) {
	while (*ids) {
		char t[560]; size_t n = strlen(ids);
		if (n > 500) { n = 500; while (n && ids[n] != ',') n--; }
		snprintf(t, sizeof t, "=.id=%.*s", (int)n, ids);
		w_fmt("%s/filter/remove", FW(fam)); w_word(t);
		if (a_go(NULL, NULL, NULL) == 0) return 0;
		ids += n; if (*ids == ',') ids++;
	}
	return 1;
}

/* is everything in place? why not, otherwise */
static const char *r_wrong(const fwnow *f, const char *sum, long n) {
	const char *c;
	if (!f->hook) return "the way into its rules is missing";
	if (f->hookoff) return "the way into its rules is switched off";
	if (f->late) return "other rules come before the way into its rules";
	if (!(c = strstr(f->hookc, "[")) || strncmp(c + 1, sum, strlen(sum))) return "the rules are other ones";
	if (f->n[f->hookset - 'a'] != n) return "some of its rules are missing";
	return NULL;
}

/* "@" -> the set of chains */
static void r_word(const char *kv, int set) {
	char t[600]; size_t k = 0; const char *eq = strchr(kv, '=');
	int at = eq && (!strncmp(kv, "chain=", 6) || !strncmp(kv, "jump-target=", 12));
	t[k++] = '=';
	for (; *kv && k < sizeof t - 1; kv++) t[k++] = at && *kv == '@' ? (char)set : *kv;
	t[k] = 0;
	w_word(t);
}
/* a line's words: 1 = the command was sent and taken */
static int r_line(int fam, const char *cmd, const char *line, int set, const char *before, const char *sum) {
	buf b = { 0 }; char *s, *t; int r;
	b_str(&b, line);
	w_fmt("%s/filter/%s", FW(fam), cmd);
	for (s = b.p; s && *s; s = t) {
		if ((t = strchr(s, '\t'))) *t++ = 0;
		if (sum && !strncmp(s, "comment=", 8)) { w_fmt("=%s [%s]", s, sum); continue; }
		r_word(s, set);
	}
	if (before) w_word(before);
	r = a_go(NULL, NULL, NULL);
	b_free(&b);
	return r;
}

static void c_rules(int fam, char *in) {
	char **l = NULL, *s, *nl, sum[16]; size_t n = 0, i; uint32_t h = 2166136261u; fwnow f; int set, r; long put = 0; buf hook = { 0 };
	for (s = in; *s; s++) h = (h ^ (unsigned char)*s) * 16777619u;
	snprintf(sum, sizeof sum, "%08x", h);
	for (s = in; s && *s; s = nl) {
		if ((nl = strchr(s, '\n'))) *nl++ = 0;
		if (!*s) continue;
		l = xrealloc(l, (n + 1) * sizeof *l); l[n++] = s;
	}
	if (!n) { fail("no rules"); return; }
	if ((r = r_fetch(fam, &f)) != 1) { fail("%s", aerr); goto end; }
	if (!r_wrong(&f, sum, (long)n - 1)) {
		/* (what an interrupted change left behind) */
		const char *old = f.ids[f.hookset == 'a'].p;
		if (old && *old) r_drop(fam, old);
		if (f.extra.n) r_drop(fam, f.extra.p);
		b_fmt(&out, "same %s %ld\n", sum, (long)n - 1);
		goto end;
	}
	set = f.hook && f.hookset == 'a' ? 'b' : 'a';
	if (f.ids[set - 'a'].n && !r_drop(fam, f.ids[set - 'a'].p)) { fail("%s", aerr); goto end; }
	for (i = 1; i < n; i++, put++)
		if ((r = r_line(fam, "add", l[i], set, NULL, NULL)) != 1) {
			char why[400]; snprintf(why, sizeof why, "%s", aerr);
			for (s = l[i]; *s; s++) if (*s == '\t') *s = ' ';
			fail("RouterOS refused a rule (%s): %s", l[i], why);
			/* none of the new ones stay */
			if (r) { fwnow g; if (r_fetch(fam, &g) == 1 && g.ids[set - 'a'].n) r_drop(fam, g.ids[set - 'a'].p); r_free(&g); }
			goto end;
		}
	/* the switch: the one rule in "forward" that leads into them */
	if (f.hook) {
		b_fmt(&hook, ".id=%s\tdisabled=no\t", f.hook); b_str(&hook, l[0]);
		r = r_line(fam, "set", hook.p, set, NULL, sum);
		if (r == 1 && f.late && f.first) { w_fmt("%s/filter/move", FW(fam)); w_fmt("=numbers=%s", f.hook); w_fmt("=destination=%s", f.first); r = a_go(NULL, NULL, NULL); }
	} else {
		char b[80]; snprintf(b, sizeof b, "=place-before=%s", f.first ? f.first : "");
		r = r_line(fam, "add", l[0], set, f.first ? b : NULL, sum);
	}
	if (r != 1) { fail("RouterOS refused the way into the rules: %s", aerr); if (r) { fwnow g; if (r_fetch(fam, &g) == 1 && g.ids[set - 'a'].n && g.hookset != set) r_drop(fam, g.ids[set - 'a'].p); r_free(&g); } goto end; }
	if (f.ids[set == 'a'].n) r_drop(fam, f.ids[set == 'a'].p);
	if (f.extra.n) r_drop(fam, f.extra.p);
	b_fmt(&out, "new %s %ld\n", sum, put);
end:
	b_free(&hook); r_free(&f); free(l);
}

static void c_check(int fam, const char *sum, long n) {
	fwnow f; const char *w;
	if (r_fetch(fam, &f) != 1) fail("%s", aerr);
	else if ((w = r_wrong(&f, sum, n))) fail("%s", w);
	r_free(&f);
}

static void cn_row(const sent *s, void *arg) {
	const char *c = s_val(s, "comment");
	(void)arg;
	if (!ours(s_val(s, "chain")) || !*c) return;
	b_cell(&out, c); b_fmt(&out, "\t%s\n", *s_val(s, "packets") ? s_val(s, "packets") : "0");
}
static void c_counters(int c, char **v) {
	int i;
	for (i = 0; i < c; i++) {
		if (!a_ready()) { fail("%s", aerr); return; }
		w_fmt("%s/filter/print", FW(atoi(v[i]))); w_word("=.proplist=chain,comment,packets"); 
		if (a_go(cn_row, NULL, NULL) != 1) { fail("%s", aerr); return; }
	}
}

/* ---------------------------------------------- the rules on and off */

/* The way into the rules works for addresses in the list "lf-on" only: all of
   them, for a minute or two - said again and again while LobbyFence runs. So
   without it (stopped, crashed, taken out, the router just started) the
   router works as if the rules were not there. */
#define ON "lf-on"
static void c_on(const char *t, int c, char **v) {
	int i;
	for (i = 0; i < c; i++) {
		int fam = atoi(v[i]) == 6 ? 6 : 4, r = -1; list l = { 0 }; size_t k;
		l.fam = fam; strcpy(l.name, ON);
		if (l_fetch(&l, 1) != 1) { fail("%s", aerr); return; }
		for (k = 0; k < l.n && r != 1; k++) {
			w_fmt("%s/address-list/set", FW(fam)); w_fmt("=.id=%s", l.e[k].id); w_fmt("=timeout=%ss", t);
			if ((r = a_go(NULL, NULL, NULL)) == 0) { fail("%s", aerr); return; }
		}
		for (k = 0; k < l.n; k++) { free(l.e[k].addr); free(l.e[k].id); }
		free(l.e);
		if (r == 1) continue;
		w_fmt("%s/address-list/add", FW(fam)); w_word("=list=" ON); w_word(fam == 6 ? "=address=::/0" : "=address=0.0.0.0/0"); w_fmt("=timeout=%ss", t);
		if (a_go(NULL, NULL, NULL) != 1) { fail("%s", aerr); return; }
	}
}
static void c_off(void) { char *v[] = { "4:" ON, "6:" ON }; c_clear(2, v); }

static void all_row(const sent *s, void *arg) {
	buf *b = arg; const char *l = s_val(s, "list");
	if (strncmp(l, "lf-", 3)) return;
	if (b->n) b_str(b, ",");
	b_str(b, s_val(s, ".id"));
}
static void c_remove(int c, char **v) {
	int fam, all = c == 1 && !strcmp(v[0], "all");
	c_off(); failed = 0;
	for (fam = 4; fam <= 6; fam += 2) {
		fwnow f; int r = r_fetch(fam, &f);
		if (r == 1) {
			if (f.hook) r = r_drop(fam, f.hook);
			if (r && f.extra.n) r = r_drop(fam, f.extra.p);
			if (r && f.ids[0].n) r = r_drop(fam, f.ids[0].p);
			if (r && f.ids[1].n) r = r_drop(fam, f.ids[1].p);
		}
		r_free(&f);
		if (r == 0) { fail("%s", aerr); return; }
		if (all && a_ready()) {
			buf b = { 0 }; const char *p;
			w_fmt("%s/address-list/print", FW(fam)); w_word("=.proplist=.id,list");
			if (a_go(all_row, &b, NULL) == 1) for (p = b.p; p && *p; ) {
				char t[560]; size_t n = strlen(p);
				if (n > 500) { n = 500; while (n && p[n] != ',') n--; }
				snprintf(t, sizeof t, "=.id=%.*s", (int)n, p); w_fmt("%s/address-list/remove", FW(fam)); w_word(t);
				if (a_go(NULL, NULL, NULL) == 0) break;
				p += n; if (*p == ',') p++;
			}
			b_free(&b);
		}
	}
	if (!all && c) c_clear(c, v);
}

/* ------------------------------------------------------- connections */

static void ct_side(const sent *s, const char *sa, const char *da, const char *sp, const char *dp, const char *pk, const char *by) {
	b_fmt(&out, "src=%s dst=%s ", s_val(s, sa), s_val(s, da));
	if (*s_val(s, sp)) b_fmt(&out, "sport=%s dport=%s ", s_val(s, sp), s_val(s, dp));
	b_fmt(&out, "packets=%s bytes=%s ", *s_val(s, pk) ? s_val(s, pk) : "0", *s_val(s, by) ? s_val(s, by) : "0");
}
static void ct_row(const sent *s, void *arg) {
	const char *p = s_val(s, "protocol"), *st = s_val(s, "tcp-state"); int fam = *(int *)arg, pn; char t[32]; size_t i;
	pn = !strcmp(p, "udp") ? 17 : !strcmp(p, "tcp") ? 6 : 0;
	if (!pn) return;
	b_fmt(&out, "%s %s %d %ld ", fam == 6 ? "ipv6     10" : "ipv4     2", p, pn, secs(*s_val(s, "timeout") ? s_val(s, "timeout") : "0s"));
	if (pn == 6) {
		for (i = 0; st[i] && i < sizeof t - 1; i++) t[i] = st[i] == '-' ? '_' : (char)toupper((unsigned char)st[i]);
		t[i] = 0; b_fmt(&out, "%s ", i ? t : "NONE");
	}
	ct_side(s, "src-address", "dst-address", "src-port", "dst-port", "orig-packets", "orig-bytes");
	ct_side(s, "reply-src-address", "reply-dst-address", "reply-src-port", "reply-dst-port", "repl-packets", "repl-bytes");
	/* (FASTTRACK: it goes past the firewall) */
	b_fmt(&out, "%smark=0 use=2\n", s_is(s, "fasttrack", 1) ? "[FASTTRACK] " : "");
}
/* entries that have one of the addresses in one of the fields */
static void ct_query(const char *const *f, int nf, int c, char **v) {
	int i, k, q = 0;
	for (i = 0; i < c; i++) for (k = 0; k < nf; k++) { w_fmt("?%s=%s", f[k], v[i]); if (++q > 1) w_word("?#|"); }
}
static void c_ct(int fam, int c, char **v) {
	static const char *const f[] = { "src-address", "reply-src-address" };
	int i = 0, k;
	do {
		k = c - i > 16 ? 16 : c - i;
		if (!a_ready()) { fail("%s", aerr); return; }
		w_fmt("%s/connection/print", FW(fam));
		w_word("=.proplist=protocol,timeout,tcp-state,fasttrack,src-address,dst-address,src-port,dst-port,orig-packets,orig-bytes,reply-src-address,reply-dst-address,reply-src-port,reply-dst-port,repl-packets,repl-bytes");
		ct_query(f, 2, k, v + i);
		if (a_go(ct_row, &fam, NULL) != 1) { fail("%s", aerr); return; }
		i += k;
	} while (i < c);
}

static void id_row(const sent *s, void *arg) { buf *b = arg; if (b->n) b_str(b, ","); b_str(b, s_val(s, ".id")); }
static void c_kick(int c, char **v) {
	static const char *const f[] = { "dst-address", "src-address", "reply-src-address" };
	int fam, i; long n = 0;
	for (fam = 4; fam <= 6; fam += 2) {
		char *w[16]; int k = 0; buf b = { 0 }; const char *p;
		for (i = 0; i <= c; i++) {
			if (i < c && (strchr(v[i], ':') != NULL) == (fam == 6)) w[k++] = v[i];
			if (!k || (k < 16 && i < c)) continue;
			if (!a_ready()) { fail("%s", aerr); b_free(&b); return; }
			w_fmt("%s/connection/print", FW(fam)); w_word("=.proplist=.id"); ct_query(f, 3, k, w);
			if (a_go(id_row, &b, NULL) != 1) { fail("%s", aerr); b_free(&b); return; }
			k = 0;
		}
		for (p = b.p; p && *p; p++) n += *p == '*';
		/* (one that ended by itself meanwhile is no matter) */
		for (p = b.p; p && *p; ) {
			const char *e = strchr(p, ','); size_t l = e ? (size_t)(e - p) : strlen(p);
			w_fmt("%s/connection/remove", FW(fam)); w_fmt("=.id=%.*s", (int)l, p);
			if (!p_sent()) { fail("%s", aerr); b_free(&b); return; }
			p += l; if (*p == ',') p++;
		}
		b_free(&b);
	}
	p_bad = 0;
	if (!p_all()) { fail("%s", aerr); return; }
	b_fmt(&out, "%ld\n", n);
}

/* --------------------------------------------- the router's network */

static void word_safe(char *o, size_t n, const char *s, int low) {
	size_t k = 0;
	for (; *s && k < n - 1; s++) o[k++] = isspace((unsigned char)*s) || (unsigned char)*s < 32 || strchr("\"'<>&\\", *s) ? '-' : (char)(low ? tolower((unsigned char)*s) : *s);
	o[k] = 0;
}
typedef struct { buf b; const char *bridges; } netf;
static void arp_row(const sent *s, void *arg) {
	netf *n = arg; char d[64], m[32]; const char *a = s_val(s, "address");
	if (s_is(s, "disabled", 1) || s_is(s, "invalid", 1) || !strcmp(a, self_ip) || !*s_val(s, "mac-address")) return;
	word_safe(d, sizeof d, s_val(s, "interface"), 0); word_safe(m, sizeof m, s_val(s, "mac-address"), 1);
	b_fmt(&n->b, "%-16s 0x1         %s         %s     *        %s\n", a, s_is(s, "complete", 0) ? "0x0" : "0x2", m, d);
}
static void lease_row(const sent *s, void *arg) {
	netf *n = arg; char m[32], h[80]; const char *a = s_val(s, "active-address"), *mac = s_val(s, "active-mac-address"), *c = s_val(s, "comment");
	if (s_is(s, "disabled", 1)) return;
	if (!*a) a = s_val(s, "address");
	if (!*mac) mac = s_val(s, "mac-address");
	if (!*a || !*mac || !strchr(a, '.')) return;
	/* (a name the user gave the lease goes before the one the device says) */
	word_safe(h, sizeof h, *c && s_is(s, "dynamic", 0) && strcmp(c, "defconf") ? c : s_val(s, "host-name"), 0);
	word_safe(m, sizeof m, mac, 1);
	b_fmt(&n->b, "0 %s %s %s *\n", m, a, *h ? h : "*");
}
static void br_row(const sent *s, void *arg) { char d[64]; word_safe(d, sizeof d, s_val(s, "name"), 0); b_fmt(arg, " %s ", d); }
static void route_row(const sent *s, void *arg) {
	netf *n = arg; char gw[300], *p, *q, d[64], k[70];
	if (!s_is(s, "active", 1)) return;
	/* (some print it as "192.168.1.1%ether1", a point-to-point one as "pppoe-out1"; several with commas) */
	snprintf(gw, sizeof gw, "%s", *s_val(s, "immediate-gw") ? s_val(s, "immediate-gw") : s_val(s, "gateway"));
	for (p = gw; p && *p; p = q) {
		char *pc;
		if ((q = strchr(p, ','))) *q++ = 0;
		pc = strchr(p, '%');
		word_safe(d, sizeof d, pc ? pc + 1 : p, 0);
		if (pc) *pc = 0;
		snprintf(k, sizeof k, " %s ", d);
		/* (the way out is on the LAN: an access point - its neighbours are devices) */
		if (!*d || (n->bridges && strstr(n->bridges, k))) continue;
		if (pc) b_fmt(&n->b, "default via %s dev %s\n", p, d); else b_fmt(&n->b, "default dev %s\n", d);
	}
}
static void nb6_row(const sent *s, void *arg) {
	netf *n = arg; char d[64], m[32], st[32]; size_t i;
	if (!*s_val(s, "mac-address")) return;
	word_safe(d, sizeof d, s_val(s, "interface"), 0); word_safe(m, sizeof m, s_val(s, "mac-address"), 1); word_safe(st, sizeof st, s_val(s, "status"), 0);
	for (i = 0; st[i]; i++) st[i] = (char)toupper((unsigned char)st[i]);
	b_fmt(&n->b, "%s dev %s lladdr %s %s\n", s_val(s, "address"), d, m, *st ? st : "STALE");
}
static int put_file(const char *dir, const char *name, const buf *b) {
	char p[300], t[320]; int fd; size_t i = 0;
	snprintf(p, sizeof p, "%s/%s", dir, name); snprintf(t, sizeof t, "%s.new", p);
	if ((fd = open(t, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600)) < 0) { fail("%s: %s", t, strerror(errno)); return 0; }
	while (i < b->n) { ssize_t n = write(fd, b->p + i, b->n - i); if (n <= 0) break; i += (size_t)n; }
	close(fd);
	if (i < b->n || rename(t, p)) { unlink(t); fail("%s: %s", p, strerror(errno)); return 0; }
	return 1;
}
static void c_net(const char *dir) {
	static const struct { const char *file, *path, *props, *q[3]; row_fn row; int six; } T[] = {
		{ "ros.arp", "/ip/arp/print", "address,mac-address,interface,complete,disabled,invalid", { 0 }, arp_row, 0 },
		{ "ros.leases", "/ip/dhcp-server/lease/print", "address,mac-address,active-address,active-mac-address,host-name,comment,dynamic,disabled", { 0 }, lease_row, 0 },
		{ "ros.route4", "/ip/route/print", "gateway,immediate-gw,active", { "?dst-address=0.0.0.0/0" }, route_row, 0 },
		{ "ros.route6", "/ipv6/route/print", "gateway,immediate-gw,active", { "?dst-address=::/0" }, route_row, 1 },
		{ "ros.neigh6", "/ipv6/neighbor/print", "address,mac-address,interface,status", { 0 }, nb6_row, 1 },
	};
	buf br = { 0 }; size_t i; int k;
	if (!a_ready()) { fail("%s", aerr); return; }
	w_word("/interface/bridge/print"); w_word("=.proplist=name");
	if (a_go(br_row, &br, NULL) == 0) { fail("%s", aerr); return; }
	for (i = 0; i < sizeof T / sizeof *T; i++) {
		netf n = { { 0 }, br.p }; int r;
		if (!i) b_str(&n.b, "IP address       HW type     Flags       HW address            Mask     Device\n");
		w_word(T[i].path); w_fmt("=.proplist=%s", T[i].props);
		for (k = 0; k < 3 && T[i].q[k]; k++) w_word(T[i].q[k]);
		r = a_go(T[i].row, &n, NULL);
		/* (no DHCP server, IPv6 switched off: an empty table) */
		if (r == 0) { fail("%s", aerr); b_free(&n.b); break; }
		if (r == 1 || T[i].six || i == 1) put_file(dir, T[i].file, &n.b); else fail("%s: %s", T[i].path, aerr);
		b_free(&n.b);
	}
	b_free(&br);
}

/* ------------------------------------------------- plain access */

static void get_row(const sent *s, void *arg) {
	buf t = { 0 }; char *p, *q; int first = 1;
	b_str(&t, arg);
	for (p = t.p; p && *p; p = q) {
		if ((q = strchr(p, ','))) *q++ = 0;
		if (!first) b_str(&out, "\t");
		b_cell(&out, s_val(s, p)); first = 0;
	}
	b_str(&out, "\n"); b_free(&t);
}
static void c_get(int c, char **v) {
	int i;
	if (!a_ready()) { fail("%s", aerr); return; }
	w_fmt("%s/print", v[0]); w_fmt("=.proplist=%s", v[1]);
	for (i = 2; i < c; i++) w_word(v[i]);
	if (a_go(get_row, v[1], NULL) != 1) fail("%s", aerr);
}
static void do_row(const sent *s, void *arg) { int i; (void)arg; for (i = 1; i < s->n; i++) { if (i > 1) b_str(&out, "\t"); b_cell(&out, s_word(s, i) + (*s_word(s, i) == '=')); } b_str(&out, "\n"); }
static void c_do(int c, char **v) {
	buf r = { 0 }; int i, k;
	if (!a_ready()) { fail("%s", aerr); return; }
	for (i = 0; i < c; i++) w_word(v[i]);
	k = a_go(do_row, NULL, &r);
	if (k != 1) fail("%s", aerr);
	if (r.n) { b_cell(&out, r.p); b_str(&out, "\n"); }
	b_free(&r);
}

/* ------------------------------------------------------- the service */

static int quitting;

static void command(int c, char **v, char *in) {
	const char *n = c ? v[0] : "";
	if (!strcmp(n, "ping")) { if (a_ready()) b_str(&out, "ok\n"); else fail("%s", aerr); }
	else if (!strcmp(n, "get") && c >= 3) c_get(c - 1, v + 1);
	else if (!strcmp(n, "do") && c >= 2) c_do(c - 1, v + 1);
	else if (!strcmp(n, "lists")) c_lists(in);
	else if (!strcmp(n, "members")) c_members(c - 1, v + 1);
	else if (!strcmp(n, "clear")) c_clear(c - 1, v + 1);
	else if (!strcmp(n, "rules") && c == 2) c_rules(atoi(v[1]) == 6 ? 6 : 4, in);
	else if (!strcmp(n, "check") && c == 4) c_check(atoi(v[1]) == 6 ? 6 : 4, v[2], atol(v[3]));
	else if (!strcmp(n, "counters")) c_counters(c - 1, v + 1);
	else if (!strcmp(n, "on") && c >= 3) c_on(v[1], c - 2, v + 2);
	else if (!strcmp(n, "off")) c_off();
	else if (!strcmp(n, "ct") && c >= 2) c_ct(atoi(v[1]) == 6 ? 6 : 4, c - 2, v + 2);
	else if (!strcmp(n, "kick")) c_kick(c - 1, v + 1);
	else if (!strcmp(n, "net") && c == 2) c_net(v[1]);
	else if (!strcmp(n, "log") && c == 3) {
		const char *p = !strcmp(v[1], "err") || !strcmp(v[1], "crit") ? "/log/error" : !strcmp(v[1], "warning") ? "/log/warning" : "/log/info";
		if (!a_ready()) fail("%s", aerr);
		else { w_word(p); w_fmt("=message=%s", v[2]); if (a_go(NULL, NULL, NULL) != 1) fail("%s", aerr); }
	}
	else if (!strcmp(n, "remove")) c_remove(c - 1, v + 1);
	else if (!strcmp(n, "stop")) quitting = 1;
	else { fail("lf-ros: unknown command \"%s\"", n); failed = 2; }
}

static int rd_all(int fd, void *p, size_t n) {
	size_t i = 0;
	while (i < n) { ssize_t k = read(fd, (char *)p + i, n - i); if (k < 0 && errno == EINTR) continue; if (k <= 0) return 0; i += (size_t)k; }
	return 1;
}
static int wr_all(int fd, const void *p, size_t n) {
	size_t i = 0;
	while (i < n) { ssize_t k = send(fd, (const char *)p + i, n - i, MSG_NOSIGNAL); if (k < 0 && errno == EINTR) continue; if (k <= 0) return 0; i += (size_t)k; }
	return 1;
}
/* the socket: numbers of 4 bytes, texts with their length first */
static int rd_text(int fd, char **t, size_t *n) {
	uint32_t l;
	if (!rd_all(fd, &l, 4) || l > IN_MAX) return 0;
	*t = xrealloc(NULL, (size_t)l + 1);
	if (!rd_all(fd, *t, l)) { free(*t); *t = NULL; return 0; }
	(*t)[l] = 0; if (n) *n = l;
	return 1;
}
static int wr_text(int fd, const char *t, size_t n) { uint32_t l = (uint32_t)n; return wr_all(fd, &l, 4) && (!n || wr_all(fd, t, n)); }

static const char *sock_path(void) {
	static char p[100];
	snprintf(p, sizeof p, "%s/ros.sock", env("LF_RUN", "/tmp/lobbyfence"));
	return p;
}

static char *slurp(const char *f) {
	buf b = { 0 }; char t[512]; ssize_t n; int fd = open(f, O_RDONLY | O_CLOEXEC);
	if (fd < 0) return NULL;
	while ((n = read(fd, t, sizeof t)) > 0) b_add(&b, t, (size_t)n);
	close(fd);
	while (b.n && strchr("\r\n", b.p[b.n - 1])) b.p[--b.n] = 0;
	return b.p ? b.p : xstrdup("");
}

static void sig_quit(int s) { (void)s; unlink(sock_path()); _exit(0); }

static int serve(void) {
	struct sockaddr_un a = { .sun_family = AF_UNIX }; int l, lk; char lp[120];
	const char *pf = env("LF_ROS_PASSFILE", "");
	/* one at a time (the lock goes with the process) */
	snprintf(lp, sizeof lp, "%s.lock", sock_path());
	if ((lk = open(lp, O_RDWR | O_CREAT | O_CLOEXEC, 0600)) < 0 || flock(lk, LOCK_EX | LOCK_NB)) return 0;
	user = xstrdup(env("LF_ROS_USER", "lobbyfence"));
	pass = *pf ? slurp(pf) : NULL;
	if (!pass) pass = xstrdup(env("LF_ROS_PASS", ""));
	unsetenv("LF_ROS_PASS");
	signal(SIGPIPE, SIG_IGN); signal(SIGHUP, SIG_IGN); signal(SIGTERM, sig_quit); signal(SIGINT, sig_quit);
	strncpy(a.sun_path, sock_path(), sizeof a.sun_path - 1);
	unlink(a.sun_path);
	umask(077);
	if ((l = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0)) < 0 || bind(l, (struct sockaddr *)&a, sizeof a) || listen(l, 32)) { fprintf(stderr, "lf-ros: %s: %s\n", a.sun_path, strerror(errno)); return 1; }
	while (!quitting) {
		int fd = accept4(l, NULL, NULL, SOCK_CLOEXEC), c = 0, i; uint32_t n; char **v, *in = NULL;
		struct timeval tv = { 30, 0 };
		if (fd < 0) { if (errno == EINTR || errno == ECONNABORTED) continue; break; }
		setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv); setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
		if (!rd_all(fd, &n, 4) || n > 20000) { close(fd); continue; }
		v = xrealloc(NULL, (n + 1) * sizeof *v);
		while ((uint32_t)c < n && rd_text(fd, &v[c], NULL)) c++;
		if ((uint32_t)c == n && rd_text(fd, &in, NULL)) {
			out.n = err.n = 0; failed = 0; p_open = p_bad = 0; wbuf.n = 0;
			b_add(&out, "", 0); b_add(&err, "", 0);
			command(c, v, in);
			n = (uint32_t)failed;
			if (wr_all(fd, &n, 4) && wr_text(fd, out.p, out.n)) wr_text(fd, err.p, err.n);
		}
		for (i = 0; i < c; i++) free(v[i]);
		free(v); free(in); close(fd);
		/* (a big list was read or written: its memory back) */
		if (out.cap > (1 << 20)) b_free(&out);
	}
	unlink(a.sun_path);
	return 0;
}

static int dial(void) {
	struct sockaddr_un a = { .sun_family = AF_UNIX }; int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
	strncpy(a.sun_path, sock_path(), sizeof a.sun_path - 1);
	if (fd >= 0 && connect(fd, (struct sockaddr *)&a, sizeof a)) { close(fd); fd = -1; }
	return fd;
}

int main(int c, char **v) {
	int fd, i, needs_in; uint32_t n; buf in = { 0 }; char t[65536], *o = NULL, *e = NULL; size_t on = 0, en = 0; ssize_t k;
	signal(SIGPIPE, SIG_IGN);
	if (c < 2) { fputs("usage: lf-ros <command> ... (see the start of lf-ros.c)\n", stderr); return 2; }
	if (!strcmp(v[1], "serve")) return serve();
	if ((fd = dial()) < 0) {
		pid_t p;
		if (!strcmp(v[1], "stop")) return 0;
		if ((p = fork()) == 0) {
			int z = open("/dev/null", O_RDWR);
			setsid(); dup2(z, 0); dup2(z, 1); dup2(z, 2);
			if (fork()) _exit(0);
			execl("/proc/self/exe", "lf-ros", "serve", (char *)NULL);
			_exit(127);
		}
		for (i = 0; i < 60 && (fd = dial()) < 0; i++) usleep(50000);
		if (fd < 0) { fputs("lf-ros: its connection to RouterOS could not be started\n", stderr); return 1; }
	}
	needs_in = !strcmp(v[1], "lists") || !strcmp(v[1], "rules");
	while (needs_in && (k = read(0, t, sizeof t)) != 0) { if (k < 0) { if (errno == EINTR) continue; break; } b_add(&in, t, (size_t)k); if (in.n > IN_MAX) break; }
	n = (uint32_t)(c - 1);
	if (!wr_all(fd, &n, 4)) goto lost;
	for (i = 1; i < c; i++) if (!wr_text(fd, v[i], strlen(v[i]))) goto lost;
	if (!wr_text(fd, in.p ? in.p : "", in.n)) goto lost;
	if (!rd_all(fd, &n, 4) || !rd_text(fd, &o, &on) || !rd_text(fd, &e, &en)) goto lost;
	for (size_t w = 0; w < on; ) { k = write(1, o + w, on - w); if (k < 0 && errno == EINTR) continue; if (k <= 0) break; w += (size_t)k; }
	if (en) fwrite(e, 1, en, stderr);
	free(o); free(e); b_free(&in);
	return (int)n;
lost:
	if (!strcmp(v[1], "stop")) return 0;
	fputs("lf-ros: the connection to RouterOS ended meanwhile\n", stderr);
	return 1;
}
