/*
 * lf-lagd - LobbyFence's lag simulator for routers without netem
 *
 * Holds the packets the firewall sends to one NFQUEUE queue for a while,
 * then lets them go (or drops a share of them):
 *
 *   lf-lagd -q <queue> [-d <delay ms>] [-j <jitter ms>] [-l <loss %>]
 *
 *   delay   every packet waits this long (0-5000 ms, up to 3 decimals)
 *   jitter  plus/minus up to this much, at random (0-2000 ms, up to 3 decimals)
 *   loss    this share of the packets is dropped (0-100, decimals allowed)
 *
 * The firewall rule should use "--queue-bypass": if this program is not
 * running, packets pass without lag instead of being dropped. On SIGTERM /
 * SIGINT / SIGHUP every packet still waiting is let through before exiting.
 *
 * Each packet's wait starts when it arrives: the clock is read again after
 * every wait for packets (1.4.9-test27 and older read it before waiting, so
 * with a game's steady stream of packets - one every ~16 ms - a delay shorter
 * than the gap between them was used up by the wait itself: +10 ms added
 * nothing at all, +20 ms only the rest). Each packet is let go to the
 * microsecond (ppoll): 1.4.9-test45 and older waited in whole milliseconds,
 * rounded up, so a packet was held up to 1 ms too long - half a millisecond
 * on average each way, about 1 ms on the ping when both ways are delayed.
 *
 * A static program with no C library at all: it makes its own system calls,
 * so it runs on every ARM router kernel (32-bit ARM, and ARMv8 kernels that
 * run 32-bit programs: Asus HND, UniFi OS) - built with no division
 * instructions (the Netgear R7000's Cortex-A9 has none). It also builds for
 * the test machine (x86-64). Talks to the kernel over netlink directly.
 * Linux 2.6.27 and newer (signalfd).
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
typedef unsigned int u32;
typedef unsigned short u16;
typedef unsigned char u8;
typedef unsigned long long u64;
typedef long sl;
typedef unsigned long size_t;

/* ---- system calls */
#if defined(__arm__)
#define SYS_read 3
#define SYS_write 4
#define SYS_getpid 20
#define SYS_ppoll 336
#define SYS_rt_sigprocmask 175
#define SYS_clock_gettime 263
#define SYS_socket 281
#define SYS_bind 282
#define SYS_sendto 290
#define SYS_recvfrom 292
#define SYS_setsockopt 294
#define SYS_signalfd4 355
static sl sc(sl n, sl a, sl b, sl c, sl d, sl e, sl f)
{
	register sl r7 __asm__("r7") = n;
	register sl r0 __asm__("r0") = a;
	register sl r1 __asm__("r1") = b;
	register sl r2 __asm__("r2") = c;
	register sl r3 __asm__("r3") = d;
	register sl r4 __asm__("r4") = e;
	register sl r5 __asm__("r5") = f;
	__asm__ volatile("svc #0" : "+r"(r0) : "r"(r7), "r"(r1), "r"(r2), "r"(r3), "r"(r4), "r"(r5) : "memory");
	return r0;
}
#elif defined(__x86_64__)
#define SYS_read 0
#define SYS_write 1
#define SYS_ppoll 271
#define SYS_rt_sigprocmask 14
#define SYS_getpid 39
#define SYS_socket 41
#define SYS_sendto 44
#define SYS_recvfrom 45
#define SYS_bind 49
#define SYS_setsockopt 54
#define SYS_clock_gettime 228
#define SYS_signalfd4 289
static sl sc(sl n, sl a, sl b, sl c, sl d, sl e, sl f)
{
	sl r;
	register sl r10 __asm__("r10") = d;
	register sl r8 __asm__("r8") = e;
	register sl r9 __asm__("r9") = f;
	__asm__ volatile("syscall" : "=a"(r) : "a"(n), "D"(a), "S"(b), "d"(c), "r"(r10), "r"(r8), "r"(r9) : "rcx", "r11", "memory");
	return r;
}
#else
#error "lf-lagd: 32-bit ARM or x86-64 only"
#endif

/* (the compiler may call these for struct copies) */
void *memcpy(void *d, const void *s, size_t n)
{
	u8 *a = d; const u8 *b = s;
	while (n--) *a++ = *b++;
	return d;
}
void *memset(void *d, int c, size_t n)
{
	u8 *a = d;
	while (n--) *a++ = (u8)c;
	return d;
}

#define EINTR 4
#define EAGAIN 11
#define EPERM 1
#define ENOENT 2
#define EACCES 13
#define EBUSY 16
#define EINVAL 22
#define ENOBUFS 105
#define EPROTONOSUPPORT 93
#define EAFNOSUPPORT 97

#define AF_UNSPEC 0
#define AF_INET 2
#define AF_INET6 10
#define AF_NETLINK 16
#define SOCK_RAW 3
#define NETLINK_NETFILTER 12
#define SOL_SOCKET 1
#define SO_RCVBUF 8
#define MSG_DONTWAIT 0x40
#define POLLIN 1
#define CLOCK_MONOTONIC 1

/* ---- division without a divide instruction (exact, by shifting) */
static u32 udiv32(u32 n, u32 d, u32 *rem)
{
	u32 q = 0, r = 0;
	int i;
	for (i = 31; i >= 0; i--) {
		r = (r << 1) | ((n >> i) & 1);
		if (r >= d) { r -= d; q |= 1U << i; }
	}
	if (rem) *rem = r;
	return q;
}

/* ---- output (stderr), numbers by hand */
static size_t slen(const char *s) { size_t n = 0; while (s[n]) n++; return n; }
static void put(const char *s) { sc(SYS_write, 2, (sl)s, (sl)slen(s), 0, 0, 0); }
static void putu(u32 v, int width)
{
	char b[12];
	int i = 11;
	b[i] = 0;
	do { u32 r; v = udiv32(v, 10, &r); b[--i] = (char)('0' + r); width--; } while (v || width > 0);
	put(b + i);
}
static int seq(const char *a, const char *b) { while (*a && *a == *b) { a++; b++; } return *a == *b; }

static const char *errtext(sl e)
{
	switch (e) {
	case EPERM: return "Operation not permitted";
	case ENOENT: return "No such file or directory";
	case EACCES: return "Permission denied";
	case EBUSY: return "Device or resource busy";
	case EINVAL: return "Invalid argument";
	case ENOBUFS: return "No buffer space available";
	case EPROTONOSUPPORT: return "Protocol not supported";
	case EAFNOSUPPORT: return "Address family not supported by protocol";
	}
	return 0;
}
static void puterr(sl e)
{
	const char *t = errtext(e);
	if (t) put(t);
	else { put("error "); putu((u32)e, 0); }
}

/* from linux/netlink.h, linux/netfilter/nfnetlink.h and nfnetlink_queue.h */
struct nlmsghdr { u32 nlmsg_len; u16 nlmsg_type; u16 nlmsg_flags; u32 nlmsg_seq; u32 nlmsg_pid; };
struct nlattr { u16 nla_len; u16 nla_type; };
struct sockaddr_nl { u16 nl_family; u16 nl_pad; u32 nl_pid; u32 nl_groups; };
struct nfgenmsg { u8 nfgen_family; u8 version; u16 res_id; };
#define NLMSG_ALIGN(n) (((n) + 3U) & ~3U)
#define NLMSG_HDRLEN 16U
#define NLA_HDRLEN 4U
#define NLA_ALIGN(n) (((n) + 3U) & ~3U)
#define NLA_TYPE_MASK 0x3fff
#define NLM_F_REQUEST 1
#define NLM_F_ACK 4
#define NLMSG_ERROR 2
#define NFNL_SUBSYS_QUEUE	3
#define NFQNL_MSG_PACKET	0
#define NFQNL_MSG_VERDICT	1
#define NFQNL_MSG_CONFIG	2
#define NFQA_PACKET_HDR		1
#define NFQA_VERDICT_HDR	2
#define NFQA_CFG_CMD		1
#define NFQA_CFG_PARAMS		2
#define NFQA_CFG_QUEUE_MAXLEN	3
#define NFQA_CFG_MASK		4
#define NFQA_CFG_FLAGS		5
#define NFQNL_CFG_CMD_BIND	1
#define NFQNL_CFG_CMD_PF_BIND	3
#define NFQNL_CFG_CMD_PF_UNBIND	4
#define NFQNL_COPY_META		1
#define NFQA_CFG_F_FAIL_OPEN	(1 << 0)
#define NF_DROP			0
#define NF_ACCEPT		1
#define GENLEN NLMSG_ALIGN(sizeof(struct nfgenmsg))

static u16 be16(u16 v) { return (u16)((v >> 8) | (v << 8)); }
static u32 be32(u32 v) { return (v >> 24) | ((v >> 8) & 0xff00) | ((v << 8) & 0xff0000) | (v << 24); }

#define MAXPENDING 8192

struct pending { u64 at; u32 id; u8 verdict; };

static struct pending heap[MAXPENDING];
static int nheap;
static int nl = -1;
static u16 queue;
static u32 seqno;
static u64 rnd = 88172645463325252ULL;

/* the monotonic clock in microseconds */
static u64 now_us(void)
{
	sl ts[2] = { 0, 0 };
	sc(SYS_clock_gettime, CLOCK_MONOTONIC, (sl)ts, 0, 0, 0, 0);
	return (u64)(u32)ts[0] * 1000000ULL + udiv32((u32)ts[1], 1000, 0);
}

static u32 random32(void)
{
	rnd ^= rnd << 13; rnd ^= rnd >> 7; rnd ^= rnd << 17;
	return (u32)(rnd >> 16);
}
/* a random number 0 .. n-1 (multiply and shift: no division) */
static u32 random_below(u32 n) { return (u32)(((u64)random32() * n) >> 32); }

/* ------------------------------------------------------------ min-heap */

static void heap_push(u64 at, u32 id, u8 verdict)
{
	int i = nheap++, p;
	while (i > 0) {
		p = (i - 1) >> 1;
		if (heap[p].at <= at) break;
		heap[i] = heap[p];
		i = p;
	}
	heap[i].at = at; heap[i].id = id; heap[i].verdict = verdict;
}

static struct pending heap_pop(void)
{
	struct pending top = heap[0], last = heap[--nheap];
	int i = 0, c;
	while ((c = 2 * i + 1) < nheap) {
		if (c + 1 < nheap && heap[c + 1].at < heap[c].at) c++;
		if (last.at <= heap[c].at) break;
		heap[i] = heap[c];
		i = c;
	}
	heap[i] = last;
	return top;
}

/* ------------------------------------------------------------ netlink */

static void attr_put(char *buf, u32 *len, u16 type, const void *data, u16 dlen)
{
	struct nlattr *a = (struct nlattr *)(buf + *len);
	a->nla_type = type;
	a->nla_len = (u16)(NLA_HDRLEN + dlen);
	memcpy((char *)a + NLA_HDRLEN, data, dlen);
	*len += NLA_ALIGN(a->nla_len);
}

static u32 msg_start(char *buf, u16 type, u16 flags, u8 family)
{
	struct nlmsghdr *h = (struct nlmsghdr *)buf;
	struct nfgenmsg *g = (struct nfgenmsg *)(buf + NLMSG_HDRLEN);
	memset(buf, 0, NLMSG_HDRLEN + GENLEN);
	h->nlmsg_type = (u16)((NFNL_SUBSYS_QUEUE << 8) | type);
	h->nlmsg_flags = (u16)(NLM_F_REQUEST | flags);
	h->nlmsg_seq = ++seqno;
	g->nfgen_family = family;
	g->version = 0;
	g->res_id = be16(queue);
	return NLMSG_HDRLEN + GENLEN;
}

static sl msg_send(char *buf, u32 len)
{
	struct sockaddr_nl to;
	((struct nlmsghdr *)buf)->nlmsg_len = len;
	memset(&to, 0, sizeof(to));
	to.nl_family = AF_NETLINK;
	return sc(SYS_sendto, nl, (sl)buf, len, 0, (sl)&to, sizeof(to));
}

static void verdict(u32 id, u32 v)
{
	/* (a verdict for a packet that is gone already just gets an error back) */
	char buf[64];
	u32 vh[2];
	u32 len = msg_start(buf, NFQNL_MSG_VERDICT, 0, AF_UNSPEC);
	vh[0] = be32(v);
	vh[1] = be32(id);
	attr_put(buf, &len, NFQA_VERDICT_HDR, vh, sizeof(vh));
	msg_send(buf, len);
}

/* the packet id of a queued packet message, 0 = not one */
static int packet_id(struct nlmsghdr *h, u32 *id)
{
	struct nlattr *a;
	int alen;
	if (h->nlmsg_type != ((NFNL_SUBSYS_QUEUE << 8) | NFQNL_MSG_PACKET)) return 0;
	a = (struct nlattr *)((char *)h + NLMSG_HDRLEN + GENLEN);
	alen = (int)h->nlmsg_len - (int)(NLMSG_HDRLEN + GENLEN);
	while (alen >= (int)NLA_HDRLEN && a->nla_len >= NLA_HDRLEN && (int)a->nla_len <= alen) {
		if ((a->nla_type & NLA_TYPE_MASK) == NFQA_PACKET_HDR && a->nla_len >= NLA_HDRLEN + 4) {
			u32 pid;
			memcpy(&pid, (char *)a + NLA_HDRLEN, 4);
			*id = be32(pid);
			return 1;
		}
		alen -= (int)NLA_ALIGN(a->nla_len);
		a = (struct nlattr *)((char *)a + NLA_ALIGN(a->nla_len));
	}
	return 0;
}

/* the messages in one netlink read, in turn */
#define FOR_MSGS(h, buf, n) \
	for (h = (struct nlmsghdr *)(buf); (n) >= (sl)NLMSG_HDRLEN && h->nlmsg_len >= NLMSG_HDRLEN && (sl)h->nlmsg_len <= (n); \
	     (n) -= (sl)NLMSG_ALIGN(h->nlmsg_len), h = (struct nlmsghdr *)((char *)h + NLMSG_ALIGN(h->nlmsg_len)))

/* a config request, waiting for the kernel's answer: 0 or -errno */
static sl config(u8 family, u16 attr, const void *data, u16 dlen)
{
	static char ans[4096];
	char buf[256];
	u32 len = msg_start(buf, NFQNL_MSG_CONFIG, NLM_F_ACK, family);
	sl n, r;
	attr_put(buf, &len, attr, data, dlen);
	if ((r = msg_send(buf, len)) < 0) return r;
	for (;;) {
		struct nlmsghdr *h;
		n = sc(SYS_recvfrom, nl, (sl)ans, sizeof(ans), 0, 0, 0);
		if (n < 0) { if (n == -EINTR) continue; return n; }
		FOR_MSGS(h, ans, n) {
			u32 id;
			if (h->nlmsg_type == NLMSG_ERROR && h->nlmsg_seq == seqno)
				return *(int *)((char *)h + NLMSG_HDRLEN);
			if (packet_id(h, &id))   /* traffic while still setting up: no lag yet */
				verdict(id, NF_ACCEPT);
		}
	}
}

/* ------------------------------------------------------------ main */

static int parse_uint(const char *s, u32 max, u32 *out)
{
	u32 v = 0;
	if (*s == '\0') return -1;
	for (; *s; s++) {
		if (*s < '0' || *s > '9') return -1;
		v = v * 10 + (u32)(*s - '0');
		if (v > max) return -1;
	}
	*out = v;
	return 0;
}

/* "7.5" (milliseconds, up to 3 decimals) -> 7500 (microseconds); at most max ms */
static int parse_ms(const char *s, u32 max, u32 *out)
{
	u32 v = 0, frac = 0, scale = 1000;
	if (*s < '0' || *s > '9') return -1;
	for (; *s >= '0' && *s <= '9'; s++) {
		v = v * 10 + (u32)(*s - '0');
		if (v > max) return -1;
	}
	if (*s == '.') {
		s++;
		if (*s < '0' || *s > '9') return -1;
		for (; *s >= '0' && *s <= '9'; s++) {
			if (scale == 1) return -1;          /* (more than 3 decimals) */
			scale = udiv32(scale, 10, 0);
			frac += (u32)(*s - '0') * scale;
		}
	}
	if (*s) return -1;
	if (v == max && frac) return -1;
	*out = v * 1000 + frac;
	return 0;
}

/* microseconds as milliseconds: 10000 -> "10", 7500 -> "7.5" */
static void putms(u32 us)
{
	u32 rem, whole = udiv32(us, 1000, &rem);
	putu(whole, 0);
	if (rem) {
		u32 r10, r100;
		put(".");
		udiv32(rem, 10, &r10); udiv32(rem, 100, &r100);
		if (!r100) putu(udiv32(rem, 100, 0), 1);
		else if (!r10) putu(udiv32(rem, 10, 0), 2);
		else putu(rem, 3);
	}
}

/* "1.5" -> 15000 (loss in millionths: per 1 000 000) */
static int parse_loss(const char *s, u32 *out)
{
	u32 whole = 0, frac = 0, scale = 10000;
	const char *p = s;
	int digits = 0;
	if (*p == '\0') return -1;
	while (*p >= '0' && *p <= '9') { whole = whole * 10 + (u32)(*p - '0'); if (whole > 100) return -1; p++; digits++; }
	if (*p == '.') {
		p++;
		while (*p >= '0' && *p <= '9') { if (scale > 1) { scale = udiv32(scale, 10, 0); frac += (u32)(*p - '0') * scale; } p++; digits++; }
	}
	if (*p != '\0' || digits == 0) return -1;
	*out = whole * 10000 + frac;
	if (*out > 1000000) return -1;
	return 0;
}

static int usage(void)
{
	put("usage: lf-lagd -q <queue 0-65535> [-d <delay ms 0-5000>] [-j <jitter ms 0-2000>] [-l <loss % 0-100>]\n"
	    "       (delay and jitter: up to 3 decimals)\n");
	return 2;
}

int lf_main(int argc, char **argv);
int lf_main(int argc, char **argv)
{
	u32 q = 0, delay = 0, jitter = 0, loss = 0, maxlen = be32(MAXPENDING - 64), flags[2], sigmask[2];
	int i, fam, haveq = 0;
	sl r, sfd;
	struct sockaddr_nl me;
	u8 cmd[4], params[5];
	static char buf[65536];
	char sig[128];

	for (i = 1; i < argc; i++) {
		if (i + 1 >= argc) return usage();
		if (seq(argv[i], "-q")) { if (parse_uint(argv[++i], 65535, &q)) return usage(); haveq = 1; }
		else if (seq(argv[i], "-d")) { if (parse_ms(argv[++i], 5000, &delay)) return usage(); }
		else if (seq(argv[i], "-j")) { if (parse_ms(argv[++i], 2000, &jitter)) return usage(); }
		else if (seq(argv[i], "-l")) { if (parse_loss(argv[++i], &loss)) return usage(); }
		else return usage();
	}
	if (!haveq) return usage();
	queue = (u16)q;
	rnd ^= ((u64)(u32)sc(SYS_getpid, 0, 0, 0, 0, 0, 0) << 32) ^ now_us();

	nl = (int)sc(SYS_socket, AF_NETLINK, SOCK_RAW, NETLINK_NETFILTER, 0, 0, 0);
	if (nl < 0) { put("lf-lagd: netlink socket: "); puterr(-nl); put("\n"); return 3; }
	memset(&me, 0, sizeof(me));
	me.nl_family = AF_NETLINK;
	r = sc(SYS_bind, nl, (sl)&me, sizeof(me), 0, 0, 0);
	if (r < 0) { put("lf-lagd: bind: "); puterr(-r); put("\n"); return 3; }
	i = 1 << 20;
	sc(SYS_setsockopt, nl, SOL_SOCKET, SO_RCVBUF, (sl)&i, sizeof(i), 0);

	/* old kernels need the protocol families bound once (newer ones ignore it) */
	for (fam = 0; fam < 2; fam++) {
		u16 pf = be16(fam ? AF_INET6 : AF_INET);
		cmd[0] = NFQNL_CFG_CMD_PF_UNBIND; cmd[1] = 0; memcpy(cmd + 2, &pf, 2);
		config(AF_UNSPEC, NFQA_CFG_CMD, cmd, 4);
		cmd[0] = NFQNL_CFG_CMD_PF_BIND;
		config(AF_UNSPEC, NFQA_CFG_CMD, cmd, 4);
	}
	{
		u16 pf = be16(AF_INET);
		cmd[0] = NFQNL_CFG_CMD_BIND; cmd[1] = 0; memcpy(cmd + 2, &pf, 2);
	}
	r = config(AF_UNSPEC, NFQA_CFG_CMD, cmd, 4);
	if (r) {
		put("lf-lagd: queue "); putu(queue, 0); put(": ");
		if (r == -EPERM || r == -EBUSY) put("already in use"); else puterr(-r);
		put("\n");
		return 4;
	}
	memset(params, 0, sizeof(params));           /* copy range 0, metadata only */
	params[4] = NFQNL_COPY_META;
	r = config(AF_UNSPEC, NFQA_CFG_PARAMS, params, 5);
	if (r) { put("lf-lagd: queue "); putu(queue, 0); put(" settings: "); puterr(-r); put("\n"); return 4; }
	config(AF_UNSPEC, NFQA_CFG_QUEUE_MAXLEN, &maxlen, 4);
	/* queue full: let packets through rather than drop them (newer kernels) */
	flags[0] = be32(NFQA_CFG_F_FAIL_OPEN); flags[1] = be32(NFQA_CFG_F_FAIL_OPEN);
	{
		char b[256];
		u32 len = msg_start(b, NFQNL_MSG_CONFIG, NLM_F_ACK, AF_UNSPEC);
		attr_put(b, &len, NFQA_CFG_FLAGS, &flags[0], 4);
		attr_put(b, &len, NFQA_CFG_MASK, &flags[1], 4);
		msg_send(b, len);   /* an older kernel's error answer is skipped below */
	}

	/* SIGTERM, SIGINT, SIGHUP: read from a signalfd (no signal handler, so
	 * no return trampoline needed) - where the kernel has no signalfd they
	 * stay as they are and end the program at once */
	sigmask[0] = (1U << (15 - 1)) | (1U << (2 - 1)) | (1U << (1 - 1)); sigmask[1] = 0;
	sc(SYS_rt_sigprocmask, 0 /* SIG_BLOCK */, (sl)sigmask, 0, 8, 0, 0);
	sfd = sc(SYS_signalfd4, -1, (sl)sigmask, 8, 0, 0, 0);
	if (sfd < 0) sc(SYS_rt_sigprocmask, 1 /* SIG_UNBLOCK */, (sl)sigmask, 0, 8, 0, 0);

	put("lf-lagd: queue "); putu(queue, 0); put(": delay "); putms(delay); put(" ms, jitter "); putms(jitter);
	{ u32 rem, whole = udiv32(loss, 10000, &rem); put(" ms, loss "); putu(whole, 0); put("."); putu(rem, 4); put(" %\n"); }

	for (;;) {
		u64 t = now_us();
		sl n, ts[2] = { 0, 0 }, *tsp = 0;
		struct { int fd; short events, revents; } pfd[2];
		int npfd = 1;

		while (nheap > 0 && heap[0].at <= t) {
			struct pending p = heap_pop();
			verdict(p.id, p.verdict);
		}
		/* until the next packet is due, to the microsecond (a wait is at most
		   delay + jitter: 7 s) - no timeout while none waits */
		if (nheap > 0) {
			u32 rest, left = (u32)(heap[0].at - t);
			ts[0] = (sl)udiv32(left, 1000000, &rest);
			ts[1] = (sl)rest * 1000;
			tsp = ts;
		}
		pfd[0].fd = nl; pfd[0].events = POLLIN; pfd[0].revents = 0;
		if (sfd >= 0) { pfd[1].fd = (int)sfd; pfd[1].events = POLLIN; pfd[1].revents = 0; npfd = 2; }
		r = sc(SYS_ppoll, (sl)pfd, npfd, (sl)tsp, 0, 8, 0);
		if (r < 0) { if (r == -EINTR) continue; break; }
		if (r == 0) continue;
		if (npfd == 2 && (pfd[1].revents & POLLIN)) { sc(SYS_read, sfd, (sl)sig, sizeof(sig), 0, 0, 0); break; }
		if (!(pfd[0].revents & POLLIN)) continue;
		n = sc(SYS_recvfrom, nl, (sl)buf, sizeof(buf), MSG_DONTWAIT, 0, 0);
		if (n < 0) {
			if (n == -EINTR || n == -EAGAIN) continue;
			if (n == -ENOBUFS) continue;   /* we fell behind: those packets pass by fail-open / timeout */
			break;
		}
		/* the packets' wait starts now, when they arrived - not when the wait for them began */
		t = now_us();
		{
			struct nlmsghdr *h;
			FOR_MSGS(h, buf, n) {
				u32 id, d;
				if (!packet_id(h, &id)) continue;
				if (loss && random_below(1000000) < loss) {
					verdict(id, NF_DROP);
					continue;
				}
				d = delay;
				if (jitter) {
					u32 j = random_below(2 * jitter + 1);   /* 0 .. 2 x jitter */
					d = d + j >= jitter ? d + j - jitter : 0;
				}
				if (d == 0 || nheap >= MAXPENDING) verdict(id, NF_ACCEPT);
				else heap_push(t + (u64)d, id, NF_ACCEPT);
			}
		}
	}
	/* let everything still waiting go before the queue disappears */
	while (nheap > 0) {
		struct pending p = heap_pop();
		verdict(p.id, p.verdict);
	}
	return 0;
}

#if defined(__arm__)
__asm__(".text\n.global _start\n_start:\n"
	"ldr r0, [sp]\n add r1, sp, #4\n bl lf_main\n mov r7, #248\n svc #0\n");
#else
__asm__(".text\n.global _start\n_start:\n"
	"mov (%rsp), %rdi\n lea 8(%rsp), %rsi\n and $-16, %rsp\n call lf_main\n mov %eax, %edi\n mov $231, %eax\n syscall\n");
#endif
