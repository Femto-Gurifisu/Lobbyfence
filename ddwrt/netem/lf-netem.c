/*
 * lf-netem - sets up a netem queue the way "tc qdisc add ... netem" does,
 * for routers whose tc can't (DD-WRT r66951's tc fails at netem without a
 * word, while its kernel has netem built in):
 *
 *   lf-netem <device> <parent> <handle> [limit <n>] [delay <t>ms [<t>ms]] [loss <p>%]
 *   lf-netem filter <device> <parent> <prio> <mark>/<mask> <flowid>
 *
 * (the second: the "fw" filter that sends packets with a mark to a band -
 * the same tc can't add that either)
 *
 *   parent  "root", or "<major>:<minor>" in hex as tc writes it (7a:4)
 *   handle  "<major>:" in hex (81:)
 *
 * Only adds the queue; tc shows and deletes it as any other. Errors are the
 * kernel's own: "RTNETLINK answers: <what>", exit code 2 (1: wrong usage).
 *
 * Talks to the kernel over netlink directly and needs no C library at all
 * (system calls of its own), so the same file builds for the router's
 * 32-bit ARM - with no division instructions (the R7000's Cortex-A9 has
 * none) - and for the test machine. Linux 2.6.31 and newer.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
typedef unsigned int u32;
typedef unsigned short u16;
typedef unsigned char u8;
typedef unsigned long long u64;
typedef long sl;

/* ---- system calls */
#if defined(__arm__)
#define SYS_read 3
#define SYS_write 4
#define SYS_open 5
#define SYS_close 6
#define SYS_ioctl 54
#define SYS_exit_group 248
#define SYS_socket 281
#define SYS_sendto 290
#define SYS_recvfrom 292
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
#define SYS_open 2
#define SYS_close 3
#define SYS_ioctl 16
#define SYS_exit_group 231
#define SYS_socket 41
#define SYS_sendto 44
#define SYS_recvfrom 45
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
#error "ARM or x86-64 only"
#endif

/* (the compiler may call these for structure copies) */
void *memset(void *d, int c, unsigned long n) { u8 *p = d; while (n--) *p++ = (u8)c; return d; }
void *memcpy(void *d, const void *s, unsigned long n) { u8 *p = d; const u8 *q = s; while (n--) *p++ = *q++; return d; }

static unsigned long slen(const char *s) { unsigned long n = 0; while (s[n]) n++; return n; }
static int seq(const char *a, const char *b) { while (*a && *a == *b) { a++; b++; } return *a == *b; }
static void out(const char *s) { sc(SYS_write, 2, (sl)s, (sl)slen(s), 0, 0, 0); }
static void die(const char *s, int code) { out("lf-netem: "); out(s); out("\n"); sc(SYS_exit_group, code, 0, 0, 0, 0, 0); for (;;) ; }

/* n / d without a division instruction (shift and subtract) */
static u64 udiv(u64 n, u64 d)
{
	u64 q = 0, r = 0;
	int i;
	for (i = 63; i >= 0; i--) {
		r = (r << 1) | ((n >> i) & 1);
		if (r >= d) { r -= d; q |= (u64)1 << i; }
	}
	return q;
}

/* "123", "20ms" (unit given: ms), "1.5" -> value * scale (decimals kept to 4 places) */
static int num(const char *s, u64 *v, u64 scale)
{
	u64 i = 0, f = 0, fd = 1;
	int any = 0;
	while (*s >= '0' && *s <= '9') { i = i * 10 + (u64)(*s++ - '0'); any = 1; if (i > 1000000000ULL) return 0; }
	if (*s == '.') {
		s++;
		while (*s >= '0' && *s <= '9') { if (fd < 10000) { f = f * 10 + (u64)(*s - '0'); fd *= 10; } s++; any = 1; }
	}
	if (!any) return 0;
	*v = i * scale + udiv(f * scale, fd);
	return 1;
}
static int msec(const char *s, u64 *us)
{
	unsigned long n = slen(s);
	if (n < 3 || !seq(s + n - 2, "ms")) return 0;
	char b[32];
	if (n - 2 >= sizeof(b)) return 0;
	memcpy(b, s, n - 2); b[n - 2] = 0;
	return num(b, us, 1000);
}
static int hexpart(const char *s, const char **end, u32 *v)
{
	u32 x = 0;
	int any = 0;
	for (;; s++) {
		u32 c = (u8)*s;
		if (c >= '0' && c <= '9') c -= '0';
		else if (c >= 'a' && c <= 'f') c -= 'a' - 10;
		else if (c >= 'A' && c <= 'F') c -= 'A' - 10;
		else break;
		if (x > 0xfff) return 0;
		x = x * 16 + c; any = 1;
	}
	*end = s; *v = x;
	return any;
}
/* a whole 32-bit hex number (to its end) */
static int hexlong(const char *s, u32 *v)
{
	u32 x = 0;
	int n = 0;
	for (; *s; s++, n++) {
		u32 c = (u8)*s;
		if (c >= '0' && c <= '9') c -= '0';
		else if (c >= 'a' && c <= 'f') c -= 'a' - 10;
		else if (c >= 'A' && c <= 'F') c -= 'A' - 10;
		else return 0;
		if (n >= 8) return 0;
		x = x * 16 + c;
	}
	*v = x;
	return n > 0;
}
/* "7a:4" -> 0x007a0004, "81:" -> 0x00810000, "root" -> TC_H_ROOT */
static int tchandle(const char *s, u32 *h, int minor_ok)
{
	const char *e;
	u32 maj, min = 0;
	if (minor_ok && seq(s, "root")) { *h = 0xffffffffU; return 1; }
	if (!hexpart(s, &e, &maj) || *e != ':') return 0;
	if (e[1]) { if (!minor_ok || !hexpart(e + 1, &e, &min) || *e) return 0; }
	*h = (maj << 16) | min;
	return 1;
}

/* the kernel's clock for queues: microseconds -> its ticks (/proc/net/psched,
 * as tc reads it) */
static u64 ticks(u64 us)
{
	char b[80];
	u32 v[4] = { 0, 0, 0, 0 };
	int i = 0, fd = (int)sc(SYS_open, (sl)"/proc/net/psched", 0, 0, 0, 0, 0);
	sl n = fd >= 0 ? sc(SYS_read, fd, (sl)b, sizeof(b) - 1, 0, 0, 0) : -1;
	if (fd >= 0) sc(SYS_close, fd, 0, 0, 0, 0, 0);
	if (n > 0) {
		const char *p = b, *e;
		b[n] = 0;
		for (i = 0; i < 4; i++) {
			u32 x = 0, c;
			while (*p == ' ') p++;
			e = p;
			while (1) {
				c = (u8)*e;
				if (c >= '0' && c <= '9') c -= '0';
				else if (c >= 'a' && c <= 'f') c -= 'a' - 10;
				else break;
				x = x * 16 + c; e++;
			}
			if (e == p) break;
			v[i] = x; p = e;
		}
	}
	/* ticks = us * t2us / us2t * clock_res / 1e6 (tc's tc_core_time2tick) */
	if (i == 4 && v[0] && v[1] && v[2])
		return udiv(udiv(us * v[0] * (u64)v[2], v[1]), 1000000);
	return udiv(us * 1000, 64);                  /* 64 ns a tick (PSCHED_SHIFT 6) */
}

struct qopt { u32 latency, limit, loss, gap, duplicate, jitter; };

static const char *errname(int e)
{
	switch (e) {
	case 1: return "Operation not permitted";
	case 2: return "No such file or directory";
	case 12: return "Cannot allocate memory";
	case 16: return "Device or resource busy";
	case 17: return "File exists";
	case 19: return "No such device";
	case 22: return "Invalid argument";
	case 95: return "Operation not supported";
	default: return 0;
	}
}

/* the device's index: asked on an IPv4 socket (a netlink socket of an older
 * kernel - 4.4 - doesn't pass the question on to the devices) */
static u32 ifindex_of(const char *dev)
{
	u8 ifr[40];
	u32 ifindex;
	int fd;
	if (slen(dev) >= 16) die("device name too long", 1);
	memset(ifr, 0, sizeof(ifr));
	memcpy(ifr, dev, slen(dev));
	fd = (int)sc(SYS_socket, 2 /* AF_INET */, 2 /* SOCK_DGRAM */, 0, 0, 0, 0);
	if (fd < 0 || sc(SYS_ioctl, fd, 0x8933 /* SIOCGIFINDEX */, (sl)ifr, 0, 0, 0) < 0) {
		out("Cannot find device \""); out(dev); out("\"\n");
		sc(SYS_exit_group, 2, 0, 0, 0, 0, 0);
	}
	sc(SYS_close, fd, 0, 0, 0, 0, 0);
	memcpy(&ifindex, ifr + 16, 4);
	return ifindex;
}

/* an attribute at msg + *len */
static void attr(u8 *msg, u32 *len, u16 type, const void *data, u32 dl)
{
	u16 t = (u16)(4 + dl);
	memcpy(msg + *len, &t, 2); memcpy(msg + *len + 2, &type, 2);
	if (dl) memcpy(msg + *len + 4, data, dl);
	*len += (4 + dl + 3) & ~3U;
}

/* the request (nlmsghdr + tcmsg + attributes) to the kernel: 0, or its
 * words and exit code 2 */
static int ask(u8 *msg, u32 len, u16 type, u32 ifindex, u32 handle, u32 parent, u32 info)
{
	struct { u16 family, pad; u32 pid, groups; } nl = { 16, 0, 0, 0 };
	u16 flags = 0x1 | 0x4 | 0x200 | 0x400;      /* REQUEST ACK EXCL CREATE */
	u32 h32[4] = { len, (u32)type | ((u32)flags << 16), 1, 0 };
	u8 *tm = msg + 16;                          /* tcmsg: family, pad, ifindex, handle, parent, info */
	int fd;
	memcpy(msg, h32, 16);
	memset(tm, 0, 20);
	memcpy(tm + 4, &ifindex, 4); memcpy(tm + 8, &handle, 4); memcpy(tm + 12, &parent, 4); memcpy(tm + 16, &info, 4);

	fd = (int)sc(SYS_socket, 16 /* AF_NETLINK */, 3 /* SOCK_RAW */, 0 /* NETLINK_ROUTE */, 0, 0, 0);
	if (fd < 0) die("netlink socket", 2);
	if (sc(SYS_sendto, fd, (sl)msg, len, 0, (sl)&nl, sizeof(nl)) < 0) die("netlink send", 2);
	for (;;) {
		u8 r[1024];
		sl n = sc(SYS_recvfrom, fd, (sl)r, sizeof(r), 0, 0, 0);
		u32 rt;
		int err;
		if (n < 16) die("no answer from the kernel", 2);
		memcpy(&rt, r + 4, 4);
		if ((rt & 0xffff) != 2 /* NLMSG_ERROR */) continue;
		memcpy(&err, r + 16, 4);
		if (err == 0) return 0;
		{
			const char *w = errname(-err);
			char num_s[12];
			int k = 11, e = -err;
			num_s[k] = 0;
			do { int dgt = 0; while (e >= 10) { e -= 10; dgt++; } num_s[--k] = (char)('0' + e); e = dgt; } while (e && k);
			out("RTNETLINK answers: ");
			if (w) out(w); else { out("error "); out(num_s + k); }
			out("\n");
		}
		return 2;
	}
}

/* "0x1000000" or "16777216" */
static int u32arg(const char *s, u32 *v)
{
	u64 x;
	if (s[0] == '0' && (s[1] == 'x' || s[1] == 'X')) return hexlong(s + 2, v);
	if (!num(s, &x, 1) || x > 0xffffffffULL) return 0;
	*v = (u32)x;
	return 1;
}

/* lf-netem filter <device> <parent> <prio> <mark>/<mask> <flowid>: a "fw"
 * filter as "tc filter add dev D parent P protocol all prio N handle M/K fw
 * flowid F" adds it */
static int filter(int argc, char **argv)
{
	u8 msg[256];
	u32 len = 16 + 20, parent, prio, mark, mask, flowid, ifindex;
	char hm[40];
	unsigned long i, n;
	if (argc != 7) die("usage: lf-netem filter <device> <parent> <prio> <mark>/<mask> <flowid>", 1);
	if (!tchandle(argv[3], &parent, 0)) die("bad parent (major: in hex)", 1);
	if (!u32arg(argv[4], &prio) || prio == 0 || prio > 0xffff) die("bad prio", 1);
	n = slen(argv[5]);
	if (n >= sizeof(hm)) die("bad mark/mask", 1);
	memcpy(hm, argv[5], n + 1);
	for (i = 0; i < n && hm[i] != '/'; i++) ;
	if (i == n) die("bad mark/mask", 1);
	hm[i] = 0;
	if (!u32arg(hm, &mark) || !u32arg(hm + i + 1, &mask) || !mark) die("bad mark/mask", 1);
	if (!tchandle(argv[6], &flowid, 1) || flowid == 0xffffffffU) die("bad flowid", 1);
	ifindex = ifindex_of(argv[2]);
	memset(msg, 0, sizeof(msg));
	attr(msg, &len, 1 /* TCA_KIND */, "fw", 3);
	{
		u32 o = len;
		attr(msg, &len, 2 /* TCA_OPTIONS */, 0, 0);
		attr(msg, &len, 1 /* TCA_FW_CLASSID */, &flowid, 4);
		attr(msg, &len, 4 /* TCA_FW_MASK */, &mask, 4);
		u16 t = (u16)(len - o);
		memcpy(msg + o, &t, 2);
	}
	/* (info: the filter's priority, protocol "all" - ETH_P_ALL in network order) */
	return ask(msg, len, 44 /* RTM_NEWTFILTER */, ifindex, mark, parent, (prio << 16) | 0x0300);
}

int lf_main(int argc, char **argv)
{
	struct qopt q;
	u64 v, us = 0, jit = 0;
	u32 parent, handle, ifindex, len = 16 + 20;
	int i;
	const char *kind = "netem";
	u8 msg[256];

	if (argc > 1 && seq(argv[1], "filter")) return filter(argc, argv);
	if (argc < 4) die("usage: lf-netem <device> <parent> <handle> [limit <n>] [delay <t>ms [<t>ms]] [loss <p>%]\n       lf-netem filter <device> <parent> <prio> <mark>/<mask> <flowid>", 1);
	if (slen(argv[1]) >= 16) die("device name too long", 1);
	if (!tchandle(argv[2], &parent, 1)) die("bad parent (root, or major:minor in hex)", 1);
	if (!tchandle(argv[3], &handle, 0) || (handle & 0xffff)) die("bad handle (major: in hex)", 1);
	memset(&q, 0, sizeof(q));
	q.limit = 1000;
	for (i = 4; i < argc; i++) {
		if (seq(argv[i], "limit") && i + 1 < argc) {
			if (!num(argv[++i], &v, 1) || v == 0 || v > 0xffffffffULL) die("bad limit", 1);
			q.limit = (u32)v;
		} else if (seq(argv[i], "delay") && i + 1 < argc) {
			if (!msec(argv[++i], &us)) die("bad delay (e.g. 20ms)", 1);
			if (i + 1 < argc && msec(argv[i + 1], &jit)) i++;
		} else if (seq(argv[i], "loss") && i + 1 < argc) {
			char b[32];
			unsigned long n = slen(argv[++i]);
			if (n == 0 || n >= sizeof(b)) die("bad loss", 1);
			memcpy(b, argv[i], n + 1);
			if (b[n - 1] == '%') b[n - 1] = 0;
			if (!num(b, &v, 10000) || v > 1000000) die("bad loss (0 to 100%)", 1);
			/* share of 2^32-1, as tc's get_percent does */
			q.loss = (u32)udiv(v * 0xffffffffULL, 1000000);
		} else if (seq(argv[i], "--kind") && i + 1 < argc) {
			kind = argv[++i];                   /* (tests: a kernel without netem) */
		} else
			die("unknown option (limit, delay, loss)", 1);
	}
	v = ticks(us); if (v > 0xffffffffULL) die("delay too long", 1); q.latency = (u32)v;
	v = ticks(jit); if (v > 0xffffffffULL) die("jitter too long", 1); q.jitter = (u32)v;
	ifindex = ifindex_of(argv[1]);
	memset(msg, 0, sizeof(msg));
	attr(msg, &len, 1 /* TCA_KIND */, kind, (u32)slen(kind) + 1);
	attr(msg, &len, 2 /* TCA_OPTIONS */, &q, sizeof(q));
	return ask(msg, len, 36 /* RTM_NEWQDISC */, ifindex, handle, parent, 0);
}

#if defined(__arm__)
__asm__(".text\n.global _start\n_start:\n"
	"ldr r0, [sp]\n add r1, sp, #4\n bl lf_main\n mov r7, #248\n svc #0\n");
#else
__asm__(".text\n.global _start\n_start:\n"
	"mov (%rsp), %rdi\n lea 8(%rsp), %rsi\n and $-16, %rsp\n call lf_main\n mov %eax, %edi\n mov $231, %eax\n syscall\n");
#endif
