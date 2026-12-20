/* alpha FP register file crossings (docs/FP_SPLIT_PLAN.md) : what moves
 * between the integer and FP rename domains, and what recovers them.
 *  - itoft / itofs / ftoit / ftois chains, behind stores that cannot drain yet
 *  - fp branches on just-loaded, just-computed and just-moved values, half of
 *    them mispredicted with divides, loads and fcmovs on the wrong path
 *  - fcmov chains
 *  - fp stores of just-loaded / computed / moved data, read back as integers
 *  - more fp destinations in flight than a rename bank holds
 *  - loads and stores whose base register is a multiply result
 *  - fp loads over more pages than the DTB holds : under pal/toy_pal each one
 *    traps with fp operations older and younger than it in flight
 *  - fp issue out of program order : independent work passing a divide, fcmov
 *    halves apart, branches resolving before older arithmetic and branches
 *  - mt_fpcr / mf_fpcr between dynamically rounded operations
 * the co-sim checker compares every register at retire, the checksum catches
 * anything that only reaches memory.  runs with and without a PAL image.
 *
 * build : as alpha_fp_test.c
 *  ./axpcore -f alpha_fpx_test
 *  ./axpcore -f alpha_fpx_test --palcode pal/toy_pal
 */
#include <stdint.h>

volatile uint64_t tohost __attribute__((aligned(64)));
volatile uint64_t fromhost __attribute__((aligned(64)));

uint64_t stack[1024] __attribute__((aligned(16)));
asm(".globl stack_end\nstack_end = stack+8192");

static volatile uint64_t htif_buf[8] __attribute__((aligned(64)));

static void htif_write(const char *buf, uint64_t len) {
  htif_buf[0] = 64; /* SYS_write */
  htif_buf[1] = 1;
  htif_buf[2] = (uint64_t)buf;
  htif_buf[3] = len;
  tohost = (uint64_t)htif_buf;
  asm volatile("call_pal 0xb0" ::: "memory");
}

static void terminate(uint64_t code) {
  tohost = (code << 1) | 1;
  asm volatile("call_pal 0xb0" ::: "memory");
  for(;;);
}

static void print_hex(const char *tag, uint64_t v) {
  char buf[32];
  long n = 0;
  while(tag[n]) {
    buf[n] = tag[n];
    n++;
  }
  buf[n++] = '=';
  for(int i = 15; i >= 0; i--) {
    uint64_t nib = (v >> (4*i)) & 0xf;
    buf[n++] = (nib < 10) ? ('0' + nib) : ('a' + nib - 10);
  }
  buf[n++] = '\n';
  htif_write(buf, n);
}

static inline uint64_t xorshift64(uint64_t x) {
  x ^= x << 13;
  x ^= x >> 7;
  x ^= x << 17;
  return x;
}


static uint64_t g_x = 0x9e3779b97f4a7c15UL;
static uint64_t rnd(void) {
  g_x = xorshift64(g_x);
  return g_x;
}

static uint64_t g_sum = 0;
static inline void acc(uint64_t v) {
  g_sum = (g_sum * 0x100000001b3UL) ^ v;
}

#define FCLOB "$f10", "$f11", "$f12", "$f13", "$f14", "$f15", "$f16", "$f17", \
  "$f18", "$f19", "$f20", "$f21", "$f22", "$f23", "$f24", "$f25"

#define N_PAGES 64
static uint64_t mem[64] __attribute__((aligned(64)));
static uint64_t pages[N_PAGES * 1024] __attribute__((aligned(8192)));

/* a small double, exactly representable : 1.0 ... 16.0, random sign */
static uint64_t rnd_small(void) {
  uint64_t r = rnd();
  return (r << 63) | ((0x3ffUL + ((r >> 1) & 3)) << 52) | (((r >> 3) & 7) << 49);
}

static void moves(void) {
  uint64_t r, s;
  for(int i = 0; i < 400; i++) {
    uint64_t a = rnd(), b = rnd();
    /* the stores wait on a multiply; the moves pass them */
    asm volatile("mulq %2,%3,$1\n\t"
		 "stq $1,0(%4)\n\t"
		 "itoft %2,$f10\n\t"
		 "ftoit $f10,$2\n\t"
		 "addq $2,%3,$2\n\t"
		 "itofs $2,$f11\n\t"
		 "ftois $f11,$3\n\t"
		 "stl $3,8(%4)\n\t"
		 "itoft $3,$f12\n\t"
		 "cpysn $f12,$f10,$f13\n\t"
		 "ftoit $f13,$4\n\t"
		 "ldq $5,0(%4)\n\t"
		 "ldl $6,8(%4)\n\t"
		 "itoft $5,$f14\n\t"
		 "itoft $6,$f15\n\t"
		 "cpyse $f14,$f15,$f16\n\t"
		 "ftoit $f16,$7\n\t"
		 "xor $4,$5,%0\n\t"
		 "addq $6,$7,%1"
		 : "=&r"(r), "=&r"(s)
		 : "r"(a), "r"(b), "r"(&mem[i & 31])
		 : "$1", "$2", "$3", "$4", "$5", "$6", "$7", "memory", FCLOB);
    acc(r);
    acc(s);
    /* a dependent chain across both files */
    asm volatile("itoft %1,$f10\n\tftoit $f10,$1\n\taddq $1,1,$1\n\t"
		 "itoft $1,$f10\n\tftoit $f10,$1\n\taddq $1,1,$1\n\t"
		 "itoft $1,$f10\n\tftoit $f10,$1\n\taddq $1,1,$1\n\t"
		 "itoft $1,$f10\n\tftoit $f10,%0"
		 : "=r"(r) : "r"(a) : "$1", FCLOB);
    acc(r);
  }
}

static void branches(void) {
  uint64_t r;
  for(int i = 0; i < 1500; i++) {
    uint64_t *p = &mem[i & 63];
    uint64_t a = rnd_small(), b = rnd_small();
    *p = a;
    /* loaded : the wrong path starts a divide, loads and a cmov */
    asm volatile("lda %0,1($31)\n\t"
		 "itoft %2,$f11\n\t"
		 "ldt $f10,0(%1)\n\t"
		 "fblt $f10,1f\n\t"
		 "divt $f10,$f11,$f12\n\t"
		 "ldt $f13,0(%1)\n\t"
		 "fcmovgt $f13,$f12,$f11\n\t"
		 "addt $f11,$f13,$f10\n\t"
		 "lda %0,2($31)\n"
		 "1:\tftoit $f10,$1\n\t"
		 "xor $1,%0,%0\n\t"
		 "ftoit $f11,$1\n\t"
		 "addq $1,%0,%0"
		 : "=&r"(r) : "r"(p), "r"(b) : "$1", "memory", FCLOB);
    acc(r);
    /* computed and compared, then a second branch behind the first */
    asm volatile("itoft %1,$f10\n\titoft %2,$f11\n\t"
		 "cmptlt $f10,$f11,$f12\n\t"
		 "mult $f10,$f11,$f13\n\t"
		 "fbeq $f12,1f\n\t"
		 "subt $f10,$f11,$f13\n\t"
		 "sqrtt $f13,$f14\n"
		 "1:\tfbge $f13,2f\n\t"
		 "cpysn $f13,$f13,$f13\n\t"
		 "fbne $f13,2f\n\t"
		 "addt $f13,$f11,$f13\n"
		 "2:\tftoit $f13,%0"
		 : "=r"(r) : "r"(a), "r"(b) : FCLOB);
    acc(r);
    /* an integer branch mispredicted over fp work */
    asm volatile("itoft %1,$f10\n\titoft %2,$f11\n\t"
		 "srl %1,50,$1\n\t"
		 "blbs $1,1f\n\t"
		 "addt $f10,$f11,$f10\n\t"
		 "divt $f10,$f11,$f11\n\t"
		 "itoft $1,$f12\n\t"
		 "cpys $f12,$f10,$f10\n"
		 "1:\taddt $f10,$f11,$f12\n\t"
		 "ftoit $f12,%0"
		 : "=r"(r) : "r"(a), "r"(b) : "$1", FCLOB);
    acc(r);
  }
}

static void cmovs(void) {
  uint64_t r;
  for(int i = 0; i < 400; i++) {
    uint64_t a = rnd_small(), b = rnd_small(), c = (i & 3) ? rnd_small() : (rnd() << 63);
    mem[i & 63] = c;
    asm volatile("itoft %1,$f10\n\titoft %2,$f11\n\tldt $f12,0(%3)\n\t"
		 "cpys $f10,$f10,$f13\n\t"
		 "fcmovlt $f12,$f11,$f13\n\t"
		 "fcmovge $f13,$f12,$f13\n\t"
		 "fcmovne $f12,$f10,$f13\n\t"
		 "fcmoveq $f12,$f13,$f11\n\t"
		 "fcmovgt $f11,$f13,$f10\n\t"
		 "fcmovle $f10,$f11,$f10\n\t"
		 "fcmovlt $f10,$f31,$f11\n\t"
		 "addt $f10,$f11,$f10\n\taddt $f10,$f13,$f10\n\t"
		 "ftoit $f10,%0"
		 : "=r"(r) : "r"(a), "r"(b), "r"(&mem[i & 63]) : "memory", FCLOB);
    acc(r);
  }
}

static void stores(void) {
  uint64_t r, s;
  for(int i = 0; i < 400; i++) {
    uint64_t a = rnd_small(), b = rnd_small();
    uint64_t *p = &mem[(i * 4) & 63];
    asm volatile("stq %2,0(%4)\n\t"
		 "ldt $f10,0(%4)\n\t"		/* forwarded int store -> fp load */
		 "stt $f10,8(%4)\n\t"		/* just loaded */
		 "itoft %3,$f11\n\t"
		 "stt $f11,16(%4)\n\t"		/* just moved */
		 "addt $f10,$f11,$f12\n\t"
		 "stt $f12,24(%4)\n\t"		/* just computed */
		 "ldq $1,8(%4)\n\t"		/* fp store -> int load */
		 "ldq $2,16(%4)\n\t"
		 "ldq $3,24(%4)\n\t"
		 "sts $f12,0(%4)\n\t"
		 "ldl $4,0(%4)\n\t"
		 "lds $f13,0(%4)\n\t"
		 "sts $f13,4(%4)\n\t"
		 "ldq $5,0(%4)\n\t"
		 "stt $f31,8(%4)\n\t"
		 "ldq $6,8(%4)\n\t"
		 "xor $1,$2,$1\n\taddq $1,$3,%0\n\t"
		 "xor $4,$5,%1\n\taddq %1,$6,%1"
		 : "=&r"(r), "=&r"(s) : "r"(a), "r"(b), "r"(p)
		 : "$1", "$2", "$3", "$4", "$5", "$6", "memory", FCLOB);
    acc(r);
    acc(s);
  }
}

/* a divide holds the ROB head while fp destinations pile up behind it */
#define L4(o) "ldt $f12," #o "(%1)\n\tldt $f13," #o "+8(%1)\n\tldt $f14," #o "+16(%1)\n\tldt $f15," #o "+24(%1)\n\t"
#define C4 "cpys $f12,$f13,$f14\n\tcpys $f14,$f15,$f16\n\tcpysn $f16,$f12,$f13\n\tcpyse $f13,$f16,$f15\n\t"
static void exhaust(void) {
  uint64_t r;
  for(int i = 0; i < 64; i++) {
    mem[i] = rnd_small();
  }
  for(int i = 0; i < 100; i++) {
    uint64_t a = rnd_small(), b = rnd_small();
    asm volatile("itoft %2,$f10\n\titoft %3,$f11\n\tdivt $f10,$f11,$f10\n\t"
		 L4(0) L4(32) L4(64) L4(96) L4(128) L4(160) L4(192) L4(224) L4(256) L4(288)
		 "addt $f12,$f13,$f17\n\taddt $f14,$f15,$f18\n\taddt $f17,$f18,$f17\n\t"
		 "addt $f10,$f17,$f10\n\tftoit $f10,%0"
		 : "=r"(r) : "r"(mem), "r"(a), "r"(b) : "memory", FCLOB);
    acc(r);
    asm volatile("itoft %2,$f10\n\titoft %3,$f11\n\tdivt $f10,$f11,$f10\n\t"
		 L4(0) C4 C4 C4 C4 C4 C4 C4 C4 C4 C4
		 "addt $f15,$f16,$f17\n\taddt $f10,$f17,$f10\n\tftoit $f10,%0"
		 : "=r"(r) : "r"(mem), "r"(a), "r"(b) : "memory", FCLOB);
    acc(r);
  }
}

static void mulbase(void) {
  uint64_t r, s;
  for(int i = 0; i < 200; i++) {
    uint64_t *p = &mem[i & 63];
    *p = rnd_small();
    asm volatile("mulq %2,1,$1\n\tldq %0,0($1)\n\t"
		 "mulq %2,1,$2\n\tldt $f10,0($2)\n\t"
		 "cpysn $f10,$f10,$f10\n\t"
		 "mulq %2,1,$3\n\tstt $f10,0($3)\n\t"
		 "ftoit $f10,%1"
		 : "=&r"(r), "=&r"(s) : "r"(p) : "$1", "$2", "$3", "memory", FCLOB);
    acc(r);
    acc(s);
    acc(*p);
  }
}

static void faults(void) {
  uint64_t r;
  for(int i = 0; i < N_PAGES; i++) {
    pages[i * 1024 + i * 2] = rnd_small();
  }
  for(int i = 0; i < 4 * N_PAGES; i++) {
    int j = (i * 13) & (N_PAGES - 1), k = (i * 13 + 32) & (N_PAGES - 1);
    asm volatile("itoft %3,$f10\n\t"
		 "addt $f10,$f10,$f11\n\t"
		 "divt $f10,$f11,$f12\n\t"
		 "ldt $f13,0(%1)\n\t"
		 "cpys $f13,$f11,$f14\n\t"
		 "addt $f13,$f12,$f15\n\t"
		 "stt $f15,0(%2)\n\t"
		 "itoft %1,$f16\n\t"
		 "divt $f11,$f10,$f17\n\t"
		 "fcmovlt $f13,$f17,$f14\n\t"
		 "ldq $1,0(%2)\n\t"
		 "ftoit $f14,$2\n\t"
		 "ftoit $f16,$3\n\t"
		 "subq $3,%1,$3\n\t"
		 "addq $1,$2,%0\n\t"
		 "addq %0,$3,%0"
		 : "=r"(r) : "r"(&pages[j * 1024 + j * 2]), "r"(&pages[k * 1024 + k * 2]), "r"(rnd_small())
		 : "$1", "$2", "$3", "memory", FCLOB);
    acc(r);
    pages[k * 1024 + k * 2] = rnd_small();
  }
}

/* issue out of program order : a divide, or a chain behind it, waits while
 * younger independent work goes past */
static void reorder(void) {
  uint64_t r, s;
  for(int i = 0; i < 300; i++) {
    uint64_t a = rnd_small(), b = rnd_small(), c = rnd_small();
    uint64_t *p = &mem[i & 63];
    *p = c;
    /* a second divide and a user of the first wait; the rest does not.
     * $f14 and $f15 are renamed over while their old values are still wanted */
    asm volatile("itoft %2,$f10\n\titoft %3,$f11\n\tldt $f12,0(%4)\n\t"
		 "cpys $f11,$f12,$f14\n\t"
		 "divt $f10,$f11,$f13\n\t"
		 "addt $f13,$f14,$f16\n\t"
		 "divt $f11,$f10,$f17\n\t"
		 "addt $f11,$f12,$f14\n\t"
		 "mult $f14,$f12,$f15\n\t"
		 "cmptlt $f15,$f14,$f18\n\t"
		 "cpysn $f15,$f15,$f19\n\t"
		 "addt $f13,$f15,$f20\n\t"
		 "subt $f19,$f14,$f15\n\t"
		 "cpyse $f18,$f15,$f14\n\t"
		 "addt $f16,$f17,$f16\n\t"
		 "addt $f20,$f15,$f20\n\t"
		 "ftoit $f14,%0\n\t"
		 "addt $f16,$f20,$f16\n\t"
		 "ftoit $f16,%1"
		 : "=&r"(r), "=&r"(s) : "r"(a), "r"(b), "r"(p) : "memory", FCLOB);
    acc(r);
    acc(s);
    /* fcmov halves apart : the new value comes from a divide, so the low half
     * of each pair issues long before its high half, with other pairs, loads
     * and arithmetic between them */
    asm volatile("itoft %2,$f10\n\titoft %3,$f11\n\tldt $f12,0(%4)\n\t"
		 "cpys $f10,$f10,$f16\n\tcpys $f11,$f11,$f17\n\tcpys $f12,$f12,$f18\n\t"
		 "divt $f10,$f11,$f13\n\t"
		 "fcmovlt $f12,$f13,$f16\n\t"
		 "fcmovge $f12,$f10,$f17\n\t"
		 "addt $f10,$f12,$f14\n\t"
		 "fcmovgt $f14,$f13,$f18\n\t"
		 "fcmovle $f11,$f14,$f17\n\t"
		 "fcmovne $f17,$f16,$f18\n\t"
		 "ldt $f15,0(%4)\n\t"
		 "fcmovlt $f13,$f15,$f17\n\t"
		 "addt $f16,$f17,$f16\n\taddt $f16,$f18,$f16\n\t"
		 "ftoit $f17,%0\n\tftoit $f16,%1"
		 : "=&r"(r), "=&r"(s) : "r"(a), "r"(b), "r"(p) : "memory", FCLOB);
    acc(r);
    acc(s);
    /* branches pass arithmetic : the second one resolves first, while the
     * first waits for the divide.  each goes wrong about half the time */
    asm volatile("lda %0,1($31)\n\t"
		 "itoft %2,$f10\n\titoft %3,$f11\n\titoft %4,$f12\n\t"
		 "divt $f10,$f11,$f13\n\t"
		 "addt $f13,$f12,$f14\n\t"
		 "fblt $f13,1f\n\t"
		 "addt $f10,$f12,$f15\n\t"
		 "fbgt $f12,2f\n\t"
		 "cpysn $f12,$f12,$f14\n\t"
		 "lda %0,2($31)\n\t"
		 "fbge $f15,2f\n\t"
		 "divt $f15,$f11,$f14\n\t"
		 "br $31,2f\n"
		 "1:\tfblt $f10,2f\n\t"
		 "subt $f12,$f14,$f14\n\t"
		 "lda %0,3($31)\n"
		 "2:\tftoit $f14,%1"
		 : "=&r"(r), "=&r"(s) : "r"(a), "r"(b), "r"(c) : "memory", FCLOB);
    acc(r);
    acc(s);
  }
}

/* writeback slots : a chain of k adds behind a divide, then eight independent
 * operations that are all ready at once, so they issue back to back across
 * the cycle whose writeback slot the divide holds */
#define A1 "addt $f12,$f11,$f12\n\t"
#define A6 A1 A1 A1 A1 A1 A1
#define SLOT(chain)							\
  asm volatile("itoft %1,$f10\n\titoft %2,$f11\n\tcpys $f11,$f11,$f12\n\t" \
	       "divt $f10,$f11,$f13\n\t" chain				\
	       "addt $f12,$f10,$f14\n\tcpysn $f12,$f12,$f15\n\t"	\
	       "mult $f12,$f11,$f16\n\tsubt $f12,$f10,$f17\n\t"		\
	       "cmptlt $f12,$f10,$f18\n\taddt $f12,$f12,$f19\n\t"	\
	       "mult $f12,$f10,$f20\n\tcpyse $f12,$f10,$f21\n\t"	\
	       "addt $f13,$f14,$f13\n\taddt $f15,$f16,$f15\n\t"		\
	       "addt $f17,$f18,$f17\n\taddt $f19,$f20,$f19\n\t"		\
	       "addt $f13,$f15,$f13\n\taddt $f17,$f19,$f17\n\t"		\
	       "addt $f13,$f21,$f13\n\taddt $f13,$f17,$f13\n\tftoit $f13,%0" \
	       : "=r"(r) : "r"(a), "r"(b) : FCLOB);			\
  acc(r)
static void slots(void) {
  uint64_t r;
  for(int i = 0; i < 50; i++) {
    uint64_t a = rnd_small(), b = rnd_small();
    SLOT(A6);
    SLOT(A6 A1);
    SLOT(A6 A1 A1);
    SLOT(A6 A1 A1 A1);
    SLOT(A6 A1 A1 A1 A1);
  }
}

/* mt_fpcr / mf_fpcr among busy fp work : dynamic rounding before and after a
 * move must use its own mode.  only the rounding field goes into the checksum
 * (the 21264 rules of --palcode mask the rest) */
static void fpcrs(void) {
  uint64_t r, s, t;
  for(int i = 0; i < 200; i++) {
    uint64_t a = rnd_small(), b = 0x4008000000000000UL, c = rnd_small();
    uint64_t m0 = 0x8000000000000000UL | ((uint64_t)(i & 3) << 58);
    uint64_t m1 = 0x8000000000000000UL | ((uint64_t)((rnd() >> 7) & 3) << 58);
    asm volatile("itoft %3,$f10\n\titoft %4,$f11\n\titoft %5,$f12\n\t"
		 "itoft %6,$f20\n\titoft %7,$f21\n\t"
		 "mt_fpcr $f20\n\t"
		 "divt/d $f10,$f11,$f13\n\t"
		 "addt/d $f13,$f12,$f14\n\t"
		 "mf_fpcr $f15\n\t"
		 "mt_fpcr $f21\n\t"
		 "divt/d $f10,$f11,$f16\n\t"
		 "mf_fpcr $f17\n\t"
		 "mult/d $f16,$f12,$f18\n\t"
		 "fbne $f12,1f\n\t"
		 "mt_fpcr $f20\n"
		 "1:\taddt/d $f13,$f16,$f19\n\t"
		 "addt/d $f14,$f18,$f14\n\taddt/d $f14,$f19,$f14\n\t"
		 "mf_fpcr $f22\n\t"
		 "ftoit $f14,%0\n\tftoit $f15,%1\n\tftoit $f17,%2\n\tftoit $f22,$1\n\t"
		 "xor %1,$1,%1"
		 : "=&r"(r), "=&r"(s), "=&r"(t)
		 : "r"(a), "r"(b), "r"(c), "r"(m0), "r"(m1) : "$1", FCLOB);
    acc(r);
    acc((s >> 58) & 3);
    acc((t >> 58) & 3);
  }
  asm volatile("itoft %0,$f10\n\tmt_fpcr $f10" : : "r"(0x8800000000000000UL) : FCLOB);
}

int main(void) {
  moves();
  print_hex("moves", g_sum);
  branches();
  print_hex("branches", g_sum);
  cmovs();
  print_hex("cmovs", g_sum);
  stores();
  print_hex("stores", g_sum);
  exhaust();
  print_hex("exhaust", g_sum);
  mulbase();
  print_hex("mulbase", g_sum);
  faults();
  print_hex("faults", g_sum);
  reorder();
  print_hex("reorder", g_sum);
  slots();
  print_hex("slots", g_sum);
  fpcrs();
  print_hex("fpcrs", g_sum);
  terminate(0);
  return 0;
}
